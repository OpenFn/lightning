Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github07Test do
  @moduledoc """
  GITHUB-07: Admin can disconnect a project from GitHub.
  `DELETE /api/projects/:project_id/repo_connection`.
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

  defp disconnect(conn, project),
    do: delete(conn, "/api/projects/#{project.id}/repo_connection")

  @tag story: "GITHUB-07", story_line: "story"
  test "GITHUB-07 story an admin disconnects a project from GitHub",
       %{conn: conn} do
    user = github_user()
    {project, _connection} = connected_project(user, :admin)

    conn = conn |> api_conn(pat(user)) |> disconnect(project)

    assert conn.status == 204
    assert conn.resp_body == ""
    assert connections_of(project.id) == []
  end

  @tag story: "GITHUB-07", story_line: "req:1"
  test "GITHUB-07 req:1 disconnecting removes the deploy setup from the repo",
       %{conn: conn} do
    user = github_user()
    {project, _connection} = connected_project(user, :admin)

    conn = conn |> api_conn(pat(user)) |> disconnect(project)

    assert conn.status == 204
    requests = github_requests()
    assert deleted_secret?(requests), "the Actions secret wasn't removed"

    assert removed_deploy_file?(requests),
           "the deploy workflow wasn't removed from the repo"
  end

  @tag story: "GITHUB-07", story_line: "cross:role.none"
  test "GITHUB-07 cross:role.none a non-collaborator can't disconnect the project",
       %{conn: conn} do
    {project, _connection} = connected_project(Factories.insert(:user), :owner)
    user = github_user()

    conn = conn |> api_conn(pat(user)) |> disconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    assert [_still] = connections_of(project.id)
  end

  @tag story: "GITHUB-07", story_line: "cross:auth.mfa_missing"
  test "GITHUB-07 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = github_user()

    {project, _connection} =
      connected_project(user, :admin, %{requires_mfa: true})

    conn = conn |> api_conn(pat(user)) |> disconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    assert [_still] = connections_of(project.id)
  end

  @tag story: "GITHUB-07", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-07 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409",
       %{conn: conn} do
    user = github_user()
    {project, _connection} = connected_project(user, :admin)
    project = schedule_deletion!(project)

    conn = conn |> api_conn(pat(user)) |> disconnect(project)

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
    assert [_still] = connections_of(project.id)
  end

  @tag story: "GITHUB-07", story_line: "cross:auth.missing_grant"
  test "GITHUB-07 cross:auth.missing_grant a GitHub sync token can't disconnect the project",
       %{conn: conn} do
    {project, connection} = connected_project(Factories.insert(:user), :owner)

    conn = conn |> api_conn(connection.access_token) |> disconnect(project)

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
    assert [_still] = connections_of(project.id)
  end
end
