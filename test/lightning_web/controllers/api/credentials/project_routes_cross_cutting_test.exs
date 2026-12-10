defmodule LightningWeb.API.Credentials.ProjectRoutesCrossCuttingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories

  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json")}
  end

  # One request per project route this area adds, each one the caller's role
  # would otherwise allow.
  defp requests(project, credential, keychain) do
    [
      {:put, "/api/projects/#{project.id}/credentials/#{credential.id}", nil},
      {:delete, "/api/projects/#{project.id}/credentials/#{credential.id}", nil},
      {:get, "/api/projects/#{project.id}/keychain_credentials", nil},
      {:put, "/api/projects/#{project.id}/keychain_credentials/#{keychain.id}",
       %{"name" => "K", "path" => "$.k"}},
      {:delete,
       "/api/projects/#{project.id}/keychain_credentials/#{keychain.id}", nil},
      {:get, "/api/projects/#{project.id}/oauth_clients", nil}
    ]
  end

  defp send_request(conn, {verb, path, body}),
    do: dispatch(conn, @endpoint, verb, path, body && Jason.encode!(body))

  test "an owner who hasn't set up the MFA the project requires is refused on every route",
       %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: owner, role: :owner}]
      )

    credential = existing_credential(owner, project)
    keychain = insert(:keychain_credential, project: project)

    for request <- requests(project, credential, keychain) do
      conn
      |> with_pat(owner)
      |> send_request(request)
      |> assert_problem(403, :forbidden, [])
    end

    assert Projects.get_project_credential(project.id, credential.id)
  end

  test "a project scheduled for deletion answers 409 on every route to its owner",
       %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: owner, role: :owner}]
      )

    credential = existing_credential(owner, project)
    keychain = insert(:keychain_credential, project: project)

    for request <- requests(project, credential, keychain) do
      conn
      |> with_pat(owner)
      |> send_request(request)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  test "linking a credential whose external id another credential in the project already has is refused",
       %{conn: conn} do
    first_owner = insert(:user)
    owner = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: first_owner, role: :owner},
          %{user: owner, role: :editor}
        ]
      )

    insert(:credential,
      name: "First",
      user: first_owner,
      external_id: "dhis2-prod",
      project_credentials: [%{project_id: project.id}]
    )

    second =
      insert(:credential, name: "Second", user: owner, external_id: "dhis2-prod")

    conn =
      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{project.id}/credentials/#{second.id}")

    assert %{"code" => "invalid", "errors" => [%{"code" => "taken"} = entry]} =
             json_response(conn, 422)

    assert entry["pointer"] == "#/external_id"
    refute Projects.get_project_credential(project.id, second.id)
  end
end
