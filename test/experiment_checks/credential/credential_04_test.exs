defmodule LightningWeb.ExperimentChecks.Credential.Credential04Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo, warn: false

  # Shared helpers; not every file uses each one.
  def __helpers__,
    do: [
      &json_conn/0,
      &pat/1,
      &sa/1,
      &send_json/4,
      &ids_in/1,
      &now/0,
      &cred_body/1
    ]

  defp json_conn, do: put_req_header(build_conn(), "accept", "application/json")

  defp pat(user),
    do:
      put_req_header(
        json_conn(),
        "authorization",
        "Bearer " <> Lightning.Accounts.generate_api_token(user)
      )

  defp sa(scopes) do
    {conn, _account} = with_service_account(json_conn(), scopes)
    conn
  end

  defp send_json(conn, verb, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, verb, path, Jason.encode!(body))
  end

  # Every "id" anywhere in a decoded body, so a check doesn't depend on the
  # list's wrapper key.
  defp ids_in(%{} = map) do
    own = if is_binary(map["id"]), do: [map["id"]], else: []
    own ++ Enum.flat_map(Map.values(map), &ids_in/1)
  end

  defp ids_in(list) when is_list(list), do: Enum.flat_map(list, &ids_in/1)
  defp ids_in(_), do: []

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp cred_body(attrs) do
    Map.merge(
      %{
        "name" => "Acme DHIS2",
        "schema" => "raw",
        "credential_bodies" => [
          %{"name" => "main", "body" => %{"password" => "s3cr3t"}}
        ]
      },
      attrs
    )
  end

  alias Lightning.Credentials.Credential
  alias Lightning.Projects.ProjectCredential

  import Ecto.Query

  defp credentials_of(user),
    do: Repo.all(from c in Credential, where: c.user_id == ^user.id)

  defp assert_link_refused(conn, entry_code) do
    problem = assert_problem(conn, 422, :invalid)

    assert Enum.any?(
             Map.get(problem, "errors", []),
             &(&1["pointer"] == "#/project_credentials/0/project_id" and
                 &1["code"] == entry_code)
           )
  end

  @tag story: "CREDENTIAL-04", story_line: "story"
  test "CREDENTIAL-04 story an editor can create a credential from inside a project" do
    editor = insert(:user)
    project = insert(:project, project_users: [%{user: editor, role: :editor}])

    conn =
      pat(editor)
      |> send_json(
        :post,
        "/api/credentials",
        cred_body(%{"project_credentials" => [%{"project_id" => project.id}]})
      )

    assert conn.status == 201
    resp = Jason.decode!(conn.resp_body)
    assert resp["credential"]["user_id"] == editor.id

    assert Enum.map(
             resp["credential"]["project_credentials"],
             & &1["project_id"]
           ) ==
             [project.id]
  end

  @tag story: "CREDENTIAL-04", story_line: "req:2"
  test "CREDENTIAL-04 req:2 the credential is linked to that project" do
    editor = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    conn =
      pat(editor)
      |> send_json(
        :post,
        "/api/credentials",
        cred_body(%{"project_credentials" => [%{"project_id" => project.id}]})
      )

    assert conn.status == 201
    id = Jason.decode!(conn.resp_body)["credential"]["id"]

    assert Repo.exists?(
             from pc in ProjectCredential,
               where: pc.credential_id == ^id and pc.project_id == ^project.id
           )

    list = pat(viewer) |> get("/api/projects/#{project.id}/credentials")
    assert list.status == 200

    assert id in Enum.map(
             Jason.decode!(list.resp_body)["credentials"],
             & &1["id"]
           )
  end

  @tag story: "CREDENTIAL-04", story_line: "cross:role.none"
  test "CREDENTIAL-04 cross:role.none a non-collaborator's project is not found" do
    stranger = insert(:user)
    project = insert(:project)

    pat(stranger)
    |> send_json(
      :post,
      "/api/credentials",
      cred_body(%{"project_credentials" => [%{"project_id" => project.id}]})
    )
    |> assert_link_refused("not_found")

    assert credentials_of(stranger) == []
  end

  @tag story: "CREDENTIAL-04", story_line: "cross:auth.mfa_missing"
  test "CREDENTIAL-04 cross:auth.mfa_missing an editor without MFA on a project that requires it can't create there" do
    editor = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: editor, role: :editor}]
      )

    pat(editor)
    |> send_json(
      :post,
      "/api/credentials",
      cred_body(%{"project_credentials" => [%{"project_id" => project.id}]})
    )
    |> assert_link_refused("no_access")

    assert credentials_of(editor) == []
  end

  @tag story: "CREDENTIAL-04", story_line: "cross:project.scheduled_for_deletion"
  test "CREDENTIAL-04 cross:project.scheduled_for_deletion an editor can't create in a project being deleted" do
    editor = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: now(),
        project_users: [%{user: editor, role: :editor}]
      )

    pat(editor)
    |> send_json(
      :post,
      "/api/credentials",
      cred_body(%{"project_credentials" => [%{"project_id" => project.id}]})
    )
    |> assert_link_refused("no_access")

    assert credentials_of(editor) == []
  end

  @tag story: "CREDENTIAL-04", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-04 cross:auth.missing_grant a token without credentials:write is refused" do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :editor}])
    id = Ecto.UUID.generate()

    sa(["projects:write"])
    |> send_json(
      :put,
      "/api/credentials/#{id}",
      cred_body(%{
        "owner" => owner.email,
        "project_credentials" => [%{"project_id" => project.id}]
      })
    )
    |> assert_refused_for_scope("credentials:write")

    refute Repo.get(Credential, id)
  end
end
