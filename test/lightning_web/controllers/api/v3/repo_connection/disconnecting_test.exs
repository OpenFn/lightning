defmodule LightningWeb.API.V3.RepoConnection.DisconnectingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup %{conn: conn} do
    project = insert(:project)

    rc =
      insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

    admin = github_member(project, :admin)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> as_person(admin)

    {:ok, conn: conn, project: project, rc: rc}
  end

  describe "disconnecting" do
    test "removes the connection and the deploy setup from the repo", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      stub_github()

      conn = delete(conn, ~p"/api/v3/projects/#{project.id}/repo_connection")

      assert response(conn, 204) == ""
      refute Repo.get(ProjectRepoConnection, rc.id)

      secret = "OPENFN_#{String.replace(project.id, "-", "_")}_API_KEY"
      deploy = ".github/workflows/openfn-#{project.id}-deploy.yml"
      config = "openfn-#{project.id}-config.json"

      assert_received {:github, :delete,
                       "repos/someaccount/somerepo/contents/" <> ^deploy}

      assert_received {:github, :delete,
                       "repos/someaccount/somerepo/contents/" <> ^config}

      assert_received {:github, :delete,
                       "repos/someaccount/somerepo/actions/secrets/" <> ^secret}
    end

    test "answers 204 when GitHub can't be reached", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      stub_github(down: true)

      conn = delete(conn, ~p"/api/v3/projects/#{project.id}/repo_connection")

      assert response(conn, 204) == ""
      refute Repo.get(ProjectRepoConnection, rc.id)
    end

    test "a project with no connection is not found", %{conn: conn, rc: rc} do
      Repo.delete!(rc)

      conn = delete(conn, ~p"/api/v3/projects/#{rc.project_id}/repo_connection")

      assert_problem(conn, 404, :not_found, [])
    end
  end
end
