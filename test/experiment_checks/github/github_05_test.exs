Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github05Test do
  @moduledoc """
  GITHUB-05: Viewer can see whether a project's GitHub sync is healthy.
  `GET /api/projects/:project_id/repo_connection`.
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

  defp read(conn, project),
    do: get(conn, "/api/projects/#{project.id}/repo_connection")

  @tag story: "GITHUB-05", story_line: "story"
  test "GITHUB-05 story a viewer sees whether the project's GitHub sync is healthy",
       %{conn: conn} do
    user = Factories.insert(:user)
    {project, connection} = connected_project(user, :viewer)

    conn = conn |> api_conn(pat(user)) |> read(project)

    assert conn.status == 200
    assert %{"data" => data} = json(conn)
    assert data["type"] == "repo_connections"
    assert data["id"] == connection.id
    attributes = data["attributes"]
    assert attributes["repo"] == "someaccount/somerepo"
    assert attributes["branch"] == "main"
    assert attributes["verified"] == true
    assert attributes["problems"] == []
    refute Map.has_key?(attributes, "access_token")
    refute String.contains?(conn.resp_body, connection.access_token)
  end

  @tag story: "GITHUB-05", story_line: "cross:role.none"
  test "GITHUB-05 cross:role.none a non-collaborator can't see the project's sync",
       %{conn: conn} do
    {project, _connection} = connected_project(Factories.insert(:user), :owner)
    user = Factories.insert(:user)

    conn = conn |> api_conn(pat(user)) |> read(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
  end

  @tag story: "GITHUB-05", story_line: "cross:auth.mfa_missing"
  test "GITHUB-05 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = Factories.insert(:user)

    {project, _connection} =
      connected_project(user, :viewer, %{requires_mfa: true})

    conn = conn |> api_conn(pat(user)) |> read(project)

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
  end

  @tag story: "GITHUB-05", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-05 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409",
       %{conn: conn} do
    user = Factories.insert(:user)
    {project, _connection} = connected_project(user, :viewer)
    project = schedule_deletion!(project)

    conn = conn |> api_conn(pat(user)) |> read(project)

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
  end

  @tag story: "GITHUB-05", story_line: "cross:auth.missing_grant"
  test "GITHUB-05 cross:auth.missing_grant a GitHub sync token can't read the connection",
       %{conn: conn} do
    {project, connection} = connected_project(Factories.insert(:user), :owner)

    conn = conn |> api_conn(connection.access_token) |> read(project)

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
  end
end

defmodule LightningWeb.ExperimentChecks.Github.Github05FeatureOffTest do
  @moduledoc """
  GITHUB-05 with GitHub sync unconfigured on the instance. Not async: it
  changes the `:github_app` application environment.
  """
  use LightningWeb.ConnCase, async: false

  import LightningWeb.ExperimentChecks.Github.FakeGithub

  setup do
    stub_github()
    original = Application.get_env(:lightning, :github_app)
    Application.put_env(:lightning, :github_app, [])
    on_exit(fn -> Application.put_env(:lightning, :github_app, original) end)
    :ok
  end

  @tag story: "GITHUB-05", story_line: "scen:instance.feature_off"
  test "GITHUB-05 scen:instance.feature_off the instance says GitHub sync isn't offered",
       %{conn: conn} do
    user = Lightning.Factories.insert(:user)

    conn = conn |> api_conn(pat(user)) |> get("/api/instance")

    assert conn.status == 200
    assert json(conn)["data"]["github_sync"] == false
    assert json(conn)["data"]["github_connect_url"] == nil
  end
end
