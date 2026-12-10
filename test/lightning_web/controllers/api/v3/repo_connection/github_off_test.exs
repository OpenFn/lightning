defmodule LightningWeb.API.V3.RepoConnection.GithubOffTest do
  # Changes the instance's GitHub App config, which every test reads.
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    config = Application.get_env(:lightning, :github_app)
    Application.put_env(:lightning, :github_app, Keyword.delete(config, :cert))
    on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)

    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "an instance without GitHub configured offers none of the routes", %{
    conn: conn
  } do
    project = insert(:project)
    insert(:project_repo_connection, project: project)
    owner = github_member(project, :owner)

    for {method, suffix} <- [
          {:get, ""},
          {:put, ""},
          {:delete, ""},
          {:post, "/syncs"}
        ] do
      conn =
        conn
        |> as_person(owner)
        |> json_body(
          method,
          "/api/v3/projects/#{project.id}/repo_connection" <> suffix,
          connection_document()
        )

      assert_problem(conn, 501, :not_implemented, [])
    end
  end
end
