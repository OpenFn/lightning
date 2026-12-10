defmodule LightningWeb.API.V3.RepoConnections.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import Lightning.RaceHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  defp delete_mid_write(project) do
    after_first_query("project_repo_connections", project.id, fn id ->
      Repo.query!("DELETE FROM project_repo_connections WHERE project_id = $1", [
        id
      ])
    end)
  end

  test "a disconnect that loses the connection to another request answers 409",
       %{conn: conn} do
    {project, admin} = project_with(:admin)
    insert(:project_repo_connection, project: project)
    stub_github_api()
    delete_mid_write(project)

    conn = conn |> as(admin) |> delete(connection_path(project.id))

    assert_problem(conn, 409, :concurrent_edit, [])
    refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
  end

  test "a reconnect that loses the connection to another request answers 409",
       %{conn: conn} do
    {project, admin} = project_with(:admin)

    insert(:project_repo_connection,
      project: project,
      repo: "someaccount/somerepo",
      branch: "main"
    )

    stub_github_api()
    delete_mid_write(project)

    conn =
      conn
      |> as(admin)
      |> put_connection(project.id, %{"sync_direction" => "pull"})

    assert_problem(conn, 409, :concurrent_edit, [])
    refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
  end
end
