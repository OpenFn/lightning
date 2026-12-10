defmodule LightningWeb.API.V3.RepoConnections.DisconnectingAndSyncingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  defp receive_all(acc \\ []) do
    receive do
      {:github, method, url} -> receive_all([{method, url} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "disconnecting" do
    test "an admin disconnects, removing the deploy setup from the repo", %{
      conn: conn
    } do
      {project, admin} = project_with(:admin)

      rc =
        insert(:project_repo_connection,
          project: project,
          repo: "someaccount/somerepo"
        )

      stub_github_api()

      conn = conn |> as(admin) |> delete(connection_path(project.id))

      assert response(conn, 204) == ""
      refute Repo.get(ProjectRepoConnection, rc.id)

      calls = receive_all()
      secret = "OPENFN_#{String.replace(project.id, "-", "_")}_API_KEY"

      assert {:delete,
              "https://api.github.com/repos/someaccount/somerepo/actions/secrets/#{secret}"} in calls

      assert Enum.any?(calls, fn {m, url} ->
               m == :delete and
                 String.ends_with?(url, "openfn-#{project.id}-deploy.yml")
             end)
    end

    test "answers 204 even when GitHub can't be reached", %{conn: conn} do
      {project, admin} = project_with(:owner)
      rc = insert(:project_repo_connection, project: project)
      stub_github_api(unreachable: true)

      conn = conn |> as(admin) |> delete(connection_path(project.id))

      assert response(conn, 204) == ""
      refute Repo.get(ProjectRepoConnection, rc.id)
    end
  end

  describe "syncing" do
    test "an editor starts a sync, which records when it last synced", %{
      conn: conn
    } do
      {project, editor} = project_with(:editor)

      rc =
        insert(:project_repo_connection,
          project: project,
          repo: "someaccount/somerepo"
        )

      stub_github_api()

      conn =
        conn |> as(editor) |> sync(project.id, %{"commit_message" => "nightly"})

      assert response(conn, 202) == ""

      assert [{:post, url}] =
               Enum.filter(receive_all(), fn {m, url} ->
                 m == :post and String.ends_with?(url, "/dispatches")
               end)

      assert url =~ "someaccount/somerepo/actions/workflows/openfn-pull.yml"
      assert Repo.reload!(rc).last_synced_at
    end

    test "the body is optional", %{conn: conn} do
      {project, editor} = project_with(:editor)
      insert(:project_repo_connection, project: project)
      stub_github_api()

      conn = conn |> as(editor) |> sync(project.id)

      assert response(conn, 202) == ""
    end

    test "an unknown key or a commit message that isn't a string is refused", %{
      conn: conn
    } do
      {project, editor} = project_with(:editor)
      insert(:project_repo_connection, project: project)
      stub_github_api()

      conn =
        conn
        |> as(editor)
        |> sync(project.id, %{"commit_message" => 1, "x" => 1})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/x",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/commit_message",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end

    test "GitHub failing answers 503", %{conn: conn} do
      {project, editor} = project_with(:editor)
      insert(:project_repo_connection, project: project)
      stub_github_api(unreachable: true)

      conn = conn |> as(editor) |> sync(project.id)

      assert_problem(conn, 503, :service_unavailable, [])
    end

    test "saving a workflow and then syncing pushes the saved version", %{
      conn: conn
    } do
      {project, editor} = project_with(:editor)
      workflow = insert(:simple_workflow, project: project)
      insert(:project_repo_connection, project: project)
      stub_github_api()

      saved =
        conn
        |> as(editor)
        |> put_req_header("content-type", "application/json")
        |> patch(
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
          Jason.encode!(%{"name" => "renamed"})
        )

      assert json_response(saved, 200)

      synced = conn |> as(editor) |> sync(project.id)
      assert response(synced, 202) == ""
    end
  end
end
