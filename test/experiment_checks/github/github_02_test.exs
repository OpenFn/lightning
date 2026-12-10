Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github02Test do
  @moduledoc """
  GITHUB-02: Editor can save a workflow and push it to GitHub.

  The spec has no single save-and-push route, so the story is the two routes
  it does give, in order: `PATCH /api/projects/:project_id/workflows/:id`
  saves, then `POST /api/projects/:project_id/repo_connection/syncs` pushes.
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

    workflow = Factories.insert(:simple_workflow, project: project)
    {project, workflow}
  end

  defp save(conn, project, workflow, name) do
    patch(
      conn,
      "/api/projects/#{project.id}/workflows/#{workflow.id}",
      Jason.encode!(%{"name" => name})
    )
  end

  defp push_project(conn, project) do
    post(
      conn,
      "/api/projects/#{project.id}/repo_connection/syncs",
      Jason.encode!(%{"commit_message" => "Save and push from the API"})
    )
  end

  @tag story: "GITHUB-02", story_line: "story"
  test "GITHUB-02 story an editor saves a workflow and pushes it to GitHub",
       %{conn: conn} do
    user = github_user()
    {project, workflow} = connected_project(user, :editor)
    token = pat(user)

    saved =
      conn |> api_conn(token) |> save(project, workflow, "Saved and pushed")

    assert saved.status == 200
    assert json(saved)["workflow"]["name"] == "Saved and pushed"

    github_requests()

    pushed = build_conn() |> api_conn(token) |> push_project(project)
    assert pushed.status == 202
    assert pushed.resp_body == ""

    assert dispatched?(github_requests()),
           "no GitHub Action was started to push the project"
  end

  @tag story: "GITHUB-02", story_line: "cross:role.none"
  test "GITHUB-02 cross:role.none a non-collaborator can neither save nor push",
       %{conn: conn} do
    owner = Factories.insert(:user)
    {project, workflow} = connected_project(owner, :owner)
    user = github_user()
    token = pat(user)

    saved = conn |> api_conn(token) |> save(project, workflow, "Nope")
    assert saved.status == 403
    assert problem_code(saved) == "forbidden"

    pushed = build_conn() |> api_conn(token) |> push_project(project)
    assert pushed.status == 403
    assert problem_code(pushed) == "forbidden"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-02", story_line: "cross:auth.mfa_missing"
  test "GITHUB-02 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = github_user()
    {project, workflow} = connected_project(user, :editor, %{requires_mfa: true})
    token = pat(user)

    saved = conn |> api_conn(token) |> save(project, workflow, "Nope")
    assert saved.status == 403
    assert problem_code(saved) == "forbidden"

    pushed = build_conn() |> api_conn(token) |> push_project(project)
    assert pushed.status == 403
    assert problem_code(pushed) == "forbidden"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-02", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-02 cross:project.scheduled_for_deletion a project scheduled for deletion can't be saved or pushed",
       %{conn: conn} do
    user = github_user()
    {project, workflow} = connected_project(user, :editor)
    project = schedule_deletion!(project)
    token = pat(user)

    saved = conn |> api_conn(token) |> save(project, workflow, "Nope")
    assert saved.status == 409
    assert problem_code(saved) == "scheduled_for_deletion"

    pushed = build_conn() |> api_conn(token) |> push_project(project)
    assert pushed.status == 409
    assert problem_code(pushed) == "scheduled_for_deletion"
    refute dispatched?(github_requests())
  end

  @tag story: "GITHUB-02", story_line: "cross:auth.missing_grant"
  test "GITHUB-02 cross:auth.missing_grant a GitHub sync token can neither save nor push",
       %{conn: conn} do
    project = Factories.insert(:project)
    workflow = Factories.insert(:simple_workflow, project: project)
    own = Factories.insert(:project_repo_connection, project: project)

    saved = conn |> api_conn(own.access_token) |> save(project, workflow, "Nope")
    assert saved.status == 403
    assert problem_code(saved) == "insufficient_scope"

    pushed = build_conn() |> api_conn(own.access_token) |> push_project(project)
    assert pushed.status == 403
    assert problem_code(pushed) == "insufficient_scope"
  end
end
