Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github03Test do
  @moduledoc """
  GITHUB-03: Editor can sync the whole project to GitHub on demand.
  `POST /api/projects/:project_id/repo_connection/syncs`.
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

    Factories.insert(:project_repo_connection,
      project: project,
      repo: "someaccount/somerepo",
      branch: "main",
      github_installation_id: "1234"
    )

    Factories.insert(:simple_workflow, project: project)
    project
  end

  defp sync(conn, project, body \\ %{}) do
    post(
      conn,
      "/api/projects/#{project.id}/repo_connection/syncs",
      Jason.encode!(body)
    )
  end

  @tag story: "GITHUB-03", story_line: "story"
  test "GITHUB-03 story an editor syncs the whole project to GitHub on demand",
       %{conn: conn} do
    user = github_user()
    project = connected_project(user, :editor)
    token = pat(user)

    first = conn |> api_conn(token) |> sync(project)
    assert first.status == 202
    assert first.resp_body == ""
    assert dispatched?(github_requests())

    second =
      build_conn()
      |> api_conn(token)
      |> sync(project, %{"commit_message" => "On demand"})

    assert second.status == 202

    assert dispatched?(github_requests()),
           "a second call didn't start a new run"
  end

  @tag story: "GITHUB-03", story_line: "cross:role.none"
  test "GITHUB-03 cross:role.none a non-collaborator can't sync the project",
       %{conn: conn} do
    project = connected_project(Factories.insert(:user), :owner)
    user = github_user()

    conn = conn |> api_conn(pat(user)) |> sync(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-03", story_line: "cross:auth.mfa_missing"
  test "GITHUB-03 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = github_user()
    project = connected_project(user, :editor, %{requires_mfa: true})

    conn = conn |> api_conn(pat(user)) |> sync(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-03", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-03 cross:project.scheduled_for_deletion a project scheduled for deletion can't be synced",
       %{conn: conn} do
    user = github_user()
    project = user |> connected_project(:editor) |> schedule_deletion!()

    conn = conn |> api_conn(pat(user)) |> sync(project)

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-03", story_line: "cross:auth.missing_grant"
  test "GITHUB-03 cross:auth.missing_grant a GitHub sync token can't start a sync",
       %{conn: conn} do
    project = Factories.insert(:project)
    own = Factories.insert(:project_repo_connection, project: project)

    conn = conn |> api_conn(own.access_token) |> sync(project)

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
  end
end
