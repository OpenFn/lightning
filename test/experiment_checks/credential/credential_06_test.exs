defmodule LightningWeb.ExperimentChecks.Credential.Credential06Test do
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

  @tag story: "CREDENTIAL-06", story_line: "story"
  test "CREDENTIAL-06 story a viewer can list the credentials available in a project" do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])

    a =
      insert(:credential,
        user: insert(:user),
        name: "alpha",
        project_credentials: [%{project_id: project.id}]
      )

    b =
      insert(:credential,
        user: insert(:user),
        name: "Bravo",
        project_credentials: [%{project_id: project.id}]
      )

    _elsewhere = insert(:credential, user: viewer, name: "aaa-not-linked")

    conn = pat(viewer) |> get("/api/projects/#{project.id}/credentials")

    assert conn.status == 200
    resp = Jason.decode!(conn.resp_body)
    assert resp["errors"] == %{}
    assert Enum.map(resp["credentials"], & &1["id"]) == [a.id, b.id]
  end

  @tag story: "CREDENTIAL-06", story_line: "cross:role.none"
  test "CREDENTIAL-06 cross:role.none a non-collaborator gets the same answer as for a missing project" do
    stranger = insert(:user)
    project = insert(:project)
    insert(:credential, project_credentials: [%{project_id: project.id}])

    existing =
      pat(stranger)
      |> get("/api/projects/#{project.id}/credentials")
      |> assert_problem(403, :forbidden, [])

    missing =
      pat(stranger)
      |> get("/api/projects/#{Ecto.UUID.generate()}/credentials")
      |> assert_problem(403, :forbidden, [])

    assert existing == missing
  end

  @tag story: "CREDENTIAL-06", story_line: "cross:auth.mfa_missing"
  test "CREDENTIAL-06 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused" do
    viewer = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: viewer, role: :viewer}]
      )

    insert(:credential, project_credentials: [%{project_id: project.id}])

    pat(viewer)
    |> get("/api/projects/#{project.id}/credentials")
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "CREDENTIAL-06", story_line: "cross:project.scheduled_for_deletion"
  test "CREDENTIAL-06 cross:project.scheduled_for_deletion a project being deleted is refused" do
    viewer = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: now(),
        project_users: [%{user: viewer, role: :viewer}]
      )

    pat(viewer)
    |> get("/api/projects/#{project.id}/credentials")
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  @tag story: "CREDENTIAL-06", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-06 cross:auth.missing_grant a token without credentials:write is refused" do
    project = insert(:project)

    sa(["projects:write"])
    |> get("/api/projects/#{project.id}/credentials")
    |> assert_refused_for_scope("credentials:write")
  end
end
