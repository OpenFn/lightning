Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github06Test do
  @moduledoc """
  GITHUB-06: Admin can reconnect a project to GitHub without disconnecting it.
  `PUT /api/projects/:project_id/repo_connection` on a connected project.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Github.FakeGithub

  alias Lightning.Factories

  setup do
    stub_github()
    :ok
  end

  defp connected_project(user, role, attrs \\ %{}) do
    project = project_with(user, role, attrs)

    connection =
      Factories.insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

    {project, connection}
  end

  defp reconnect(conn, project) do
    put(
      conn,
      "/api/projects/#{project.id}/repo_connection",
      Jason.encode!(%{
        "github_installation_id" => "1234",
        "repo" => "someaccount/somerepo",
        "branch" => "main"
      })
    )
  end

  @tag story: "GITHUB-06", story_line: "story"
  test "GITHUB-06 story an admin reconnects a project without disconnecting it",
       %{conn: conn} do
    user = github_user()
    {project, connection} = connected_project(user, :admin)

    conn = conn |> api_conn(pat(user)) |> reconnect(project)

    assert conn.status == 200
    assert json(conn)["data"]["type"] == "repo_connections"
    assert [still] = connections_of(project.id)
    assert still.id == connection.id
    assert json(conn)["data"]["id"] == connection.id
  end

  @tag story: "GITHUB-06", story_line: "req:1"
  test "GITHUB-06 req:1 reconnecting keeps the repo and branch and replaces the deploy setup in the repo",
       %{conn: conn} do
    user = github_user()
    {project, _connection} = connected_project(user, :admin)

    conn = conn |> api_conn(pat(user)) |> reconnect(project)

    assert conn.status == 200
    attributes = json(conn)["data"]["attributes"]
    assert attributes["repo"] == "someaccount/somerepo"
    assert attributes["branch"] == "main"

    assert [still] = connections_of(project.id)
    assert still.repo == "someaccount/somerepo"
    assert still.branch == "main"

    requests = github_requests()
    assert wrote_secret?(requests), "the Actions secret wasn't written again"

    assert wrote_workflow_file?(requests),
           "the GitHub workflow files weren't written again"
  end

  @tag story: "GITHUB-06", story_line: "cross:role.none"
  test "GITHUB-06 cross:role.none a non-collaborator can't reconnect the project",
       %{conn: conn} do
    {project, _connection} = connected_project(Factories.insert(:user), :owner)
    user = github_user()

    conn = conn |> api_conn(pat(user)) |> reconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    refute wrote_secret?(github_requests())
  end

  @tag story: "GITHUB-06", story_line: "cross:auth.mfa_missing"
  test "GITHUB-06 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = github_user()

    {project, _connection} =
      connected_project(user, :admin, %{requires_mfa: true})

    conn = conn |> api_conn(pat(user)) |> reconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    refute wrote_secret?(github_requests())
  end

  @tag story: "GITHUB-06", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-06 cross:project.scheduled_for_deletion a project scheduled for deletion can't be reconnected",
       %{conn: conn} do
    user = github_user()
    {project, _connection} = connected_project(user, :admin)
    project = schedule_deletion!(project)

    conn = conn |> api_conn(pat(user)) |> reconnect(project)

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
    refute wrote_secret?(github_requests())
  end

  @tag story: "GITHUB-06", story_line: "cross:auth.missing_grant"
  test "GITHUB-06 cross:auth.missing_grant a GitHub sync token can't reconnect the project",
       %{conn: conn} do
    {project, connection} = connected_project(Factories.insert(:user), :owner)

    conn = conn |> api_conn(connection.access_token) |> reconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
  end
end
