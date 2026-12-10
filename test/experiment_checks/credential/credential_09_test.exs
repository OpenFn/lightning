defmodule LightningWeb.ExperimentChecks.Credential.Credential09Test do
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

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Workflows.Job

  import Ecto.Query

  defp linked?(credential, project),
    do:
      Repo.exists?(
        from pc in ProjectCredential,
          where:
            pc.credential_id == ^credential.id and pc.project_id == ^project.id
      )

  @tag story: "CREDENTIAL-09", story_line: "story"
  test "CREDENTIAL-09 story the credential owner can share a credential with projects" do
    owner = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    credential = insert(:credential, user: owner)

    conn =
      pat(owner)
      |> put("/api/projects/#{project.id}/credentials/#{credential.id}")

    assert conn.status == 201
    assert linked?(credential, project)

    list = pat(viewer) |> get("/api/projects/#{project.id}/credentials")
    assert list.status == 200

    assert credential.id in Enum.map(
             Jason.decode!(list.resp_body)["credentials"],
             & &1["id"]
           )
  end

  @tag story: "CREDENTIAL-09", story_line: "req:1"
  test "CREDENTIAL-09 req:1 the owner must belong to each project" do
    owner = insert(:user)
    project = insert(:project)
    credential = insert(:credential, user: owner)

    problem =
      pat(owner)
      |> put("/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(422, :invalid)

    assert Enum.any?(
             Map.get(problem, "errors", []),
             &(&1["path"] == "project_id" and &1["code"] == "no_access")
           )

    refute linked?(credential, project)
  end

  @tag story: "CREDENTIAL-09", story_line: "req:2"
  test "CREDENTIAL-09 req:2 removing a project unlinks the credential from that project's jobs" do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])
    credential = insert(:credential, user: owner)
    pc = insert(:project_credential, project: project, credential: credential)
    workflow = insert(:workflow, project: project)
    job = insert(:job, workflow: workflow, project_credential: pc)

    conn =
      pat(owner)
      |> delete("/api/projects/#{project.id}/credentials/#{credential.id}")

    assert conn.status == 204
    refute linked?(credential, project)
    assert Repo.get(Job, job.id).project_credential_id == nil
  end

  @tag story: "CREDENTIAL-09", story_line: "cross:role.none"
  test "CREDENTIAL-09 cross:role.none a non-collaborator gets the same answer as for a missing project" do
    stranger = insert(:user)
    project = insert(:project)
    credential = insert(:credential, user: insert(:user))

    existing =
      pat(stranger)
      |> put("/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden, [])

    missing =
      pat(stranger)
      |> put(
        "/api/projects/#{Ecto.UUID.generate()}/credentials/#{credential.id}"
      )
      |> assert_problem(403, :forbidden, [])

    assert existing == missing
    refute linked?(credential, project)
  end

  @tag story: "CREDENTIAL-09", story_line: "cross:auth.mfa_missing"
  test "CREDENTIAL-09 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused" do
    owner = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: owner, role: :editor}]
      )

    credential = insert(:credential, user: owner)

    pat(owner)
    |> put("/api/projects/#{project.id}/credentials/#{credential.id}")
    |> assert_problem(403, :forbidden, [])

    refute linked?(credential, project)
  end

  @tag story: "CREDENTIAL-09", story_line: "cross:project.scheduled_for_deletion"
  test "CREDENTIAL-09 cross:project.scheduled_for_deletion sharing with a project being deleted is refused" do
    owner = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: now(),
        project_users: [%{user: owner, role: :editor}]
      )

    credential = insert(:credential, user: owner)

    pat(owner)
    |> put("/api/projects/#{project.id}/credentials/#{credential.id}")
    |> assert_problem(409, :scheduled_for_deletion, [])

    refute linked?(credential, project)
  end

  @tag story: "CREDENTIAL-09", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-09 cross:auth.missing_grant a token without credentials:write is refused" do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :editor}])
    credential = insert(:credential, user: owner)

    sa(["projects:write"])
    |> put("/api/projects/#{project.id}/credentials/#{credential.id}")
    |> assert_refused_for_scope("credentials:write")

    refute linked?(credential, project)
  end
end
