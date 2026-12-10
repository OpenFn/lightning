defmodule LightningWeb.API.V3.RepoConnections.FeatureOffTest do
  # Changes the instance's GitHub config, so it can't run beside other tests.
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  defp reach(conn, :get, id), do: get(conn, repo_connection_url(id))

  defp reach(conn, :put, id),
    do: put(conn, repo_connection_url(id), connection_document(%{}))

  defp reach(conn, :delete, id), do: delete(conn, repo_connection_url(id))

  defp reach(conn, :sync, id),
    do: post(conn, repo_connection_url(id) <> "/syncs", %{})

  defp connected(attrs) do
    project = insert(:project, attrs)
    insert(:project_repo_connection, project: project)
    project
  end

  describe "an instance without GitHub" do
    test "doesn't offer the routes", %{conn: conn} do
      conn = put_req_header(conn, "content-type", "application/json")
      owner = insert(:user)
      project = connected(project_users: [%{user: owner, role: :owner}])
      config = Application.get_env(:lightning, :github_app)
      Application.put_env(:lightning, :github_app, [])
      on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)

      for verb <- [:get, :put, :delete, :sync] do
        conn
        |> assign_bearer(owner)
        |> reach(verb, project.id)
        |> assert_problem(501, :not_implemented, [])
      end
    end
  end
end
