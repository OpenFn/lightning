Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github01Test do
  @moduledoc """
  GITHUB-01: Admin can connect a project to a GitHub repository and branch.
  `PUT /api/projects/:project_id/repo_connection`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Github.FakeGithub

  alias Lightning.Factories

  setup do
    stub_github()
    :ok
  end

  defp put_connection(conn, project_id, body) do
    put(conn, "/api/projects/#{project_id}/repo_connection", Jason.encode!(body))
  end

  defp body(attrs \\ %{}) do
    Map.merge(
      %{
        "github_installation_id" => "1234",
        "repo" => "someaccount/somerepo",
        "branch" => "main"
      },
      attrs
    )
  end

  @tag story: "GITHUB-01", story_line: "story"
  test "GITHUB-01 story an admin connects a project to a repo and branch",
       %{conn: conn} do
    user = github_user()
    project = project_with(user, :admin)

    conn = conn |> api_conn(pat(user)) |> put_connection(project.id, body())

    assert conn.status == 201
    assert %{"data" => data} = json(conn)
    assert data["type"] == "repo_connections"
    assert data["attributes"]["repo"] == "someaccount/somerepo"
    assert data["attributes"]["branch"] == "main"
    assert data["attributes"]["github_installation_id"] == "1234"
    refute Map.has_key?(data["attributes"], "access_token")

    assert [connection] = connections_of(project.id)
    assert connection.repo == "someaccount/somerepo"
    assert connection.branch == "main"
  end

  @tag story: "GITHUB-01", story_line: "req:1"
  test "GITHUB-01 req:1 connecting adds the deploy setup to the repo",
       %{conn: conn} do
    user = github_user()
    project = project_with(user, :admin)

    conn = conn |> api_conn(pat(user)) |> put_connection(project.id, body())

    assert conn.status == 201
    requests = github_requests()

    assert wrote_secret?(requests),
           "no Actions secret was written to the repo"

    assert wrote_workflow_file?(requests),
           "no GitHub workflow file was written to the repo"
  end

  @tag story: "GITHUB-01", story_line: "req:2"
  test "GITHUB-01 req:2 the admin chooses whether the first sync pushes the project or imports the repo",
       %{conn: conn} do
    user = github_user()
    token = pat(user)

    pull_project = project_with(user, :admin)

    pull_conn =
      conn
      |> api_conn(token)
      |> put_connection(pull_project.id, body(%{"sync_direction" => "pull"}))

    assert pull_conn.status == 201

    assert dispatched?(github_requests()),
           "sync_direction pull did not start a sync to the repo"

    deploy_project = project_with(user, :admin)

    deploy_conn =
      build_conn()
      |> api_conn(token)
      |> put_connection(
        deploy_project.id,
        body(%{
          "repo" => "someaccount/otherrepo",
          "sync_direction" => "deploy",
          "config_path" => "./config.json"
        })
      )

    assert deploy_conn.status == 201

    refute dispatched?(github_requests()),
           "sync_direction deploy pushed the project to the repo"

    assert [_connection] = connections_of(deploy_project.id)
  end

  @tag story: "GITHUB-01", story_line: "req:3"
  test "GITHUB-01 req:3 a branch can connect to only one project in a sandbox tree",
       %{conn: conn} do
    user = github_user()
    parent = project_with(user, :admin)

    Factories.insert(:project_repo_connection,
      project: parent,
      repo: "someaccount/somerepo",
      branch: "main",
      github_installation_id: "1234"
    )

    sandbox = sandbox_with(parent, user, :admin)

    conn = conn |> api_conn(pat(user)) |> put_connection(sandbox.id, body())

    assert conn.status == 422
    problem = json(conn)
    assert problem["code"] == "invalid"

    assert Enum.any?(problem["errors"] || [], fn entry ->
             entry["code"] == "tree_branch_conflict" and
               entry["pointer"] == "#/branch"
           end)

    assert connections_of(sandbox.id) == []
  end

  @tag story: "GITHUB-01", story_line: "scen:project.sandbox"
  test "GITHUB-01 scen:project.sandbox connecting a sandbox connects the sandbox only",
       %{conn: conn} do
    user = github_user()
    parent = project_with(user, :admin)
    sandbox = sandbox_with(parent, user, :admin)

    conn = conn |> api_conn(pat(user)) |> put_connection(sandbox.id, body())

    assert conn.status == 201
    assert [_connection] = connections_of(sandbox.id)
    assert connections_of(parent.id) == []
  end

  @tag story: "GITHUB-01", story_line: "cross:role.none"
  test "GITHUB-01 cross:role.none a non-collaborator is refused as if the project weren't there",
       %{conn: conn} do
    user = github_user()
    project = Factories.insert(:project)

    conn = conn |> api_conn(pat(user)) |> put_connection(project.id, body())

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    assert connections_of(project.id) == []
  end

  @tag story: "GITHUB-01", story_line: "cross:auth.mfa_missing"
  test "GITHUB-01 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused",
       %{conn: conn} do
    user = github_user()
    project = project_with(user, :admin, %{requires_mfa: true})

    conn = conn |> api_conn(pat(user)) |> put_connection(project.id, body())

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    assert connections_of(project.id) == []
  end

  @tag story: "GITHUB-01", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-01 cross:project.scheduled_for_deletion a project scheduled for deletion can't be connected",
       %{conn: conn} do
    user = github_user()
    project = user |> project_with(:admin) |> schedule_deletion!()

    conn = conn |> api_conn(pat(user)) |> put_connection(project.id, body())

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
    assert connections_of(project.id) == []
  end

  @tag story: "GITHUB-01", story_line: "cross:auth.missing_grant"
  test "GITHUB-01 cross:auth.missing_grant a GitHub sync token is refused for want of a grant",
       %{conn: conn} do
    project = Factories.insert(:project)
    own = Factories.insert(:project_repo_connection, project: project)

    conn =
      conn |> api_conn(own.access_token) |> put_connection(project.id, body())

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
  end
end

defmodule LightningWeb.ExperimentChecks.Github.Github01FeatureOffTest do
  @moduledoc """
  GITHUB-01 with GitHub sync unconfigured on the instance. Not async: it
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

  @tag story: "GITHUB-01", story_line: "scen:instance.feature_off"
  test "GITHUB-01 scen:instance.feature_off connecting isn't offered when the instance has no GitHub",
       %{conn: conn} do
    user = github_user()
    project = project_with(user, :admin)
    token = pat(user)

    instance = conn |> api_conn(token) |> get("/api/instance")
    assert instance.status == 200
    assert json(instance)["data"]["github_sync"] == false
    assert json(instance)["data"]["github_connect_url"] == nil

    put_conn =
      build_conn()
      |> api_conn(token)
      |> put(
        "/api/projects/#{project.id}/repo_connection",
        Jason.encode!(%{
          "github_installation_id" => "1234",
          "repo" => "someaccount/somerepo",
          "branch" => "main"
        })
      )

    refute put_conn.status in 200..299
    assert connections_of(project.id) == []
  end
end
