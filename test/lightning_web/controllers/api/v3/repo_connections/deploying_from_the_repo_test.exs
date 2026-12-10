defmodule LightningWeb.API.V3.RepoConnections.DeployingFromTheRepoTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.ProvisioningHelpers

  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "the repo's sync token deploys its own project and records when", %{
    conn: conn
  } do
    project = insert(:project)
    repo_connection = insert(:project_repo_connection, project: project)
    %{body: body} = valid_payload(project.id)

    conn =
      conn
      |> put_bearer(repo_connection.access_token)
      |> post(~p"/api/provision", body)

    assert json_response(conn, 201)["data"]["id"] == project.id
    assert Repo.reload!(repo_connection).last_deployed_at
  end

  test "the repo's sync token can't deploy another project", %{conn: conn} do
    project = insert(:project)
    other = insert(:project)
    repo_connection = insert(:project_repo_connection, project: project)
    %{body: body} = valid_payload(other.id)

    conn =
      conn
      |> put_bearer(repo_connection.access_token)
      |> post(~p"/api/provision", body)

    assert_problem(conn, 403, :forbidden, [])
    refute Repo.reload!(repo_connection).last_deployed_at
  end

  test "a person's deploy isn't recorded as one from the repo", %{conn: conn} do
    user = insert(:user)
    project = insert(:project, project_users: [%{user: user, role: :owner}])
    repo_connection = insert(:project_repo_connection, project: project)
    %{body: body} = valid_payload(project.id)

    conn =
      conn
      |> LightningWeb.ConnHelpers.assign_bearer(user)
      |> post(~p"/api/provision", body)

    assert json_response(conn, 201)
    refute Repo.reload!(repo_connection).last_deployed_at
  end
end
