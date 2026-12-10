defmodule LightningWeb.API.V3.RepoConnection.SyncingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  @dispatch "repos/someaccount/somerepo/actions/workflows/openfn-pull.yml/dispatches"

  setup %{conn: conn} do
    project = insert(:project)

    rc =
      insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

    editor = github_member(project, :editor)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> as_person(editor)

    {:ok, conn: conn, project: project, rc: rc, editor: editor}
  end

  defp sync(conn, project, body \\ %{}),
    do:
      json_body(
        conn,
        :post,
        ~p"/api/v3/projects/#{project.id}/repo_connection/syncs",
        body
      )

  describe "syncing the whole project to GitHub on demand" do
    test "an editor starts the sync and it is recorded", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      stub_github()

      conn = sync(conn, project)

      assert response(conn, 202) == ""
      assert_received {:github, :post, @dispatch}

      assert %ProjectRepoConnection{last_synced_at: %DateTime{}} =
               Repo.reload!(rc)
    end

    test "sends the commit message given, or one naming the person", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      for {body, message} <- [
            {%{"commit_message" => "nightly"}, "nightly"},
            {%{}, "user #{editor.email} initiated a sync from Lightning"}
          ] do
        stub_github()

        conn = sync(conn, project, body)

        assert response(conn, 202) == ""
        assert_received {:github_body, @dispatch, sent}

        assert %{"inputs" => %{"commitMessage" => ^message}} =
                 Jason.decode!(sent)
      end
    end

    test "a project whose names collide in the export is refused", %{
      conn: conn,
      project: project
    } do
      for name <- ["My Flow", "My-Flow"] do
        {:ok, _} =
          insert(:simple_workflow, name: name, project: project)
          |> Lightning.Workflows.Snapshot.create()
      end

      stub_github()

      conn = sync(conn, project)

      assert_problem(conn, 409, :export_conflict, [])
      refute_received {:github, :post, @dispatch}
    end

    test "GitHub failing is refused and not recorded", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      stub_github(down: true)

      conn = sync(conn, project)

      assert_problem(conn, 503, :service_unavailable, [])
      assert %ProjectRepoConnection{last_synced_at: nil} = Repo.reload!(rc)
    end

    test "a plan without GitHub sync is refused", %{conn: conn, project: project} do
      for reason <- [:exceeds_limit, :github_not_in_plan] do
        Mox.expect(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
          %{type: :github_sync}, _context ->
            {:error, reason, %Lightning.Extensions.Message{text: "upgrade"}}
        end)

        stub_github()

        conn = sync(conn, project)

        assert_problem(conn, 402, :exceeds_limit, [])
      end
    end

    test "a body with unknown keys or a message that isn't text is refused", %{
      conn: conn,
      project: project
    } do
      conn = sync(conn, project, %{"commit_message" => 5, "branch" => "dev"})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/branch",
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

    test "a project with no connection is not found", %{
      conn: conn,
      editor: editor
    } do
      project = insert(:project)
      insert(:project_user, project: project, user: editor, role: :editor)

      conn = sync(conn, project)

      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "saving a workflow and pushing it to GitHub" do
    test "an editor saves the workflow, then the sync commits it", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      workflow = insert(:simple_workflow, project: project)
      stub_github()

      conn =
        json_body(
          conn,
          :patch,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
          %{"name" => "renamed"}
        )

      assert %{"workflow" => %{"name" => "renamed"}} = json_response(conn, 200)

      conn =
        conn
        |> recycle()
        |> put_req_header("accept", "application/json")
        |> put_req_header(
          "authorization",
          get_req_header(conn, "authorization") |> hd()
        )
        |> sync(project, %{"commit_message" => "renamed a workflow"})

      assert response(conn, 202) == ""
      assert_received {:github, :post, @dispatch}

      assert %ProjectRepoConnection{last_synced_at: %DateTime{}} =
               Repo.reload!(rc)
    end
  end
end
