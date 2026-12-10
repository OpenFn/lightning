defmodule LightningWeb.API.V3.RepoConnections.FeatureOffTest do
  # Changes the instance's GitHub configuration, so it can't run beside
  # other tests.
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  setup do
    config = Application.get_env(:lightning, :github_app)
    Application.put_env(:lightning, :github_app, Keyword.delete(config, :cert))
    on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)
  end

  test "an instance without GitHub sync configured answers 501 on every route",
       %{conn: conn} do
    {project, owner} = project_with(:owner)
    insert(:project_repo_connection, project: project)

    for request <- [
          &get(&1, connection_path(project.id)),
          &put_connection(&1, project.id, connect_attrs()),
          &delete(&1, connection_path(project.id)),
          &sync(&1, project.id)
        ] do
      conn = conn |> as(owner) |> request.()
      assert_problem(conn, 501, :not_implemented, [])
    end
  end

  test "a caller without standing still hears 403", %{conn: conn} do
    {project, _owner} = project_with(:owner)

    conn = conn |> as(insert(:user)) |> get(connection_path(project.id))

    assert_problem(conn, 403, :forbidden, [])
  end
end
