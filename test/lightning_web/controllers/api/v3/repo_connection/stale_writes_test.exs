defmodule LightningWeb.API.V3.RepoConnection.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup %{conn: conn} do
    project = insert(:project)
    owner = github_member(project, :owner)
    stub_github()

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> as_person(owner)

    {:ok, conn: conn, project: project}
  end

  defp connected(project),
    do:
      insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

  # Deletes the connection once the request has looked it up by project.
  defp delete_mid_write(project) do
    after_first_query("project_repo_connections", project.id, fn id ->
      Repo.query!("DELETE FROM project_repo_connections WHERE project_id = $1", [
        id
      ])
    end)
  end

  describe "stale writes" do
    test "disconnecting a connection another request removed", %{
      conn: conn,
      project: project
    } do
      connected(project)
      delete_mid_write(project)

      conn = delete(conn, ~p"/api/v3/projects/#{project.id}/repo_connection")

      assert_problem(conn, 409, :concurrent_edit, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "reconnecting a connection another request removed", %{
      conn: conn,
      project: project
    } do
      connected(project)
      delete_mid_write(project)

      conn =
        json_body(
          conn,
          :put,
          ~p"/api/v3/projects/#{project.id}/repo_connection",
          connection_document()
        )

      assert_problem(conn, 409, :concurrent_edit, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "syncing a connection another request removed", %{
      conn: conn,
      project: project
    } do
      connected(project)
      delete_mid_write(project)

      conn =
        json_body(
          conn,
          :post,
          ~p"/api/v3/projects/#{project.id}/repo_connection/syncs",
          %{}
        )

      assert_problem(conn, 409, :concurrent_edit, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "connecting a project another request connected meanwhile reconnects it",
         %{conn: conn, project: project} do
      after_first_query("project_repo_connections", project.id, fn _id ->
        connected(project)
      end)

      conn =
        json_body(
          conn,
          :put,
          ~p"/api/v3/projects/#{project.id}/repo_connection",
          connection_document()
        )

      assert %{"data" => %{"id" => id}} = json_response(conn, 200)

      assert %ProjectRepoConnection{id: ^id} =
               Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end
  end
end
