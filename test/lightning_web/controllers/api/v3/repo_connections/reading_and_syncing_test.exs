defmodule LightningWeb.API.V3.RepoConnections.ReadingAndSyncingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.GithubHelpers, only: [set_valid_github_oauth_token!: 1]
  import Mox

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup :verify_on_exit!

  setup %{conn: conn} do
    project = insert(:project)

    connection =
      insert(:project_repo_connection,
        project: project,
        repo: "openfn/malaria",
        branch: "main",
        github_installation_id: "1234"
      )

    %{
      conn: put_req_header(conn, "content-type", "application/json"),
      project: project,
      connection: connection
    }
  end

  defp as(conn, project, role) do
    user = insert(:user) |> set_valid_github_oauth_token!() |> Repo.reload!()
    insert(:project_user, project: project, user: user, role: role)
    assign_bearer(conn, user)
  end

  describe "reading" do
    test "a viewer sees the connection, whether the repo is set up and when it last synced each way",
         %{conn: conn, project: project, connection: connection} do
      stub_github()
      pushed = ~U[2026-12-01 10:00:00.000000Z]
      deployed = ~U[2026-12-02 11:30:00.000000Z]

      connection
      |> Ecto.Changeset.change(
        last_synced_to_github_at: pushed,
        last_deployed_from_github_at: deployed
      )
      |> Repo.update!()

      conn = conn |> as(project, :viewer) |> get(repo_connection_url(project.id))

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "repo-connections",
                 "id" => connection.id,
                 "attributes" => %{
                   "repo" => "openfn/malaria",
                   "branch" => "main",
                   "github_installation_id" => "1234",
                   "config_path" => "./openfn-#{project.id}-config.json",
                   "verified" => true,
                   "problems" => [],
                   "last_synced_to_github_at" => "2026-12-01T10:00:00.000000Z",
                   "last_deployed_from_github_at" =>
                     "2026-12-02T11:30:00.000000Z",
                   "inserted_at" => DateTime.to_iso8601(connection.inserted_at),
                   "updated_at" => DateTime.to_iso8601(connection.updated_at)
                 },
                 "relationships" => %{
                   "project" => %{
                     "data" => %{"type" => "projects", "id" => project.id}
                   }
                 },
                 "links" => %{
                   "self" => endpoint_url(repo_connection_url(project.id))
                 }
               }
             }
    end

    test "lists everything missing from the repo", %{
      conn: conn,
      project: project
    } do
      stub_github(
        missing: [
          ".github/workflows/openfn-#{project.id}-deploy.yml",
          api_secret_name(project.id)
        ]
      )

      conn = conn |> as(project, :viewer) |> get(repo_connection_url(project.id))

      assert %{"verified" => false, "problems" => problems} =
               json_response(conn, 200)["data"]["attributes"]

      assert problems == ["missing_deploy_yml", "missing_api_secret"]
    end

    test "GitHub being unreachable doesn't fail the request",
         %{conn: conn, project: project} do
      stub_github(down: true)

      conn = conn |> as(project, :viewer) |> get(repo_connection_url(project.id))

      assert %{"verified" => false, "problems" => ["github_unreachable"]} =
               json_response(conn, 200)["data"]["attributes"]
    end

    test "a project with no connection is 404", %{conn: conn} do
      project = insert(:project)
      conn = conn |> as(project, :viewer) |> get(repo_connection_url(project.id))
      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "syncing to GitHub" do
    test "an editor starts the Action that commits the project, with a default message",
         %{conn: conn, project: project, connection: connection} do
      stub_github()

      conn =
        conn
        |> as(project, :editor)
        |> post(repo_connection_url(project.id) <> "/syncs", %{})

      assert response(conn, 202) == ""

      assert {:post,
              "/repos/openfn/malaria/actions/workflows/openfn-pull.yml/dispatches"} in github_calls()

      assert %{last_synced_to_github_at: %DateTime{}} =
               Repo.reload!(connection)
    end

    test "takes a commit message", %{conn: conn, project: project} do
      test = self()

      Mox.stub(Lightning.Tesla.Mock, :call, fn
        %{
          method: :post,
          url: "https://api.github.com/repos/" <> _ = url,
          body: body
        },
        _opts ->
          if String.ends_with?(url, "/dispatches"),
            do: send(test, {:dispatch, body})

          {:ok, %Tesla.Env{status: 204, body: ""}}

        %{url: "https://api.github.com/app/" <> _}, _opts ->
          {:ok, %Tesla.Env{status: 201, body: %{"token" => "t"}}}

        %{url: "https://api.github.com/repos/openfn/malaria"}, _opts ->
          {:ok, %Tesla.Env{status: 200, body: %{"default_branch" => "main"}}}
      end)

      conn =
        conn
        |> as(project, :editor)
        |> post(repo_connection_url(project.id) <> "/syncs", %{
          "data" => %{
            "type" => "repo-connection-syncs",
            "attributes" => %{"commit_message" => "Fix the intake job"}
          }
        })

      assert response(conn, 202) == ""
      assert_received {:dispatch, body}
      assert body =~ "Fix the intake job"
    end

    test "answers 503 when GitHub doesn't answer", %{
      conn: conn,
      project: project
    } do
      stub_github(down: true)

      conn =
        conn
        |> as(project, :editor)
        |> post(repo_connection_url(project.id) <> "/syncs", %{})

      assert_problem(conn, 503, :service_unavailable, [])
    end

    test "a plan without GitHub sync answers 402", %{
      conn: conn,
      project: project
    } do
      stub_github()

      Mox.stub(
        Lightning.Extensions.MockUsageLimiter,
        :limit_action,
        fn _action, _context ->
          {:error, :too_many_runs,
           %Lightning.Extensions.Message{text: "Upgrade to sync with GitHub"}}
        end
      )

      conn =
        conn
        |> as(project, :editor)
        |> post(repo_connection_url(project.id) <> "/syncs", %{})

      assert_problem(conn, 402, :exceeds_limit, [])
    end

    test "a project with no connection is 404", %{conn: conn} do
      project = insert(:project)

      conn =
        conn
        |> as(project, :editor)
        |> post(repo_connection_url(project.id) <> "/syncs", %{})

      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "saving a workflow and pushing it to GitHub" do
    test "an editor changes the workflow, then syncs it",
         %{conn: conn, project: project} do
      stub_github()
      workflow = insert(:simple_workflow, project: project)
      conn = as(conn, project, :editor)

      updated =
        patch(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}", %{
          "name" => "renamed",
          "lock_version" => workflow.lock_version
        })

      assert %{"name" => "renamed"} =
               json_response(updated, 200)["workflow"] ||
                 json_response(updated, 200)

      synced = post(conn, repo_connection_url(project.id) <> "/syncs", %{})

      assert response(synced, 202) == ""

      assert {:post,
              "/repos/openfn/malaria/actions/workflows/openfn-pull.yml/dispatches"} in github_calls()
    end
  end

  describe "disconnecting" do
    test "an admin removes the connection and the deploy setup from the repo",
         %{conn: conn, project: project} do
      stub_github()

      conn =
        conn |> as(project, :admin) |> delete(repo_connection_url(project.id))

      assert response(conn, 204) == ""
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)

      calls = github_calls()
      secret = api_secret_name(project.id)

      assert {:delete,
              "/repos/openfn/malaria/contents/.github/workflows/openfn-#{project.id}-deploy.yml"} in calls

      assert {:delete, "/repos/openfn/malaria/actions/secrets/#{secret}"} in calls
    end

    test "answers 204 even when GitHub can't be reached",
         %{conn: conn, project: project} do
      stub_github(down: true)

      conn =
        conn |> as(project, :owner) |> delete(repo_connection_url(project.id))

      assert response(conn, 204) == ""
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "a connection another request removes mid-write is 409 concurrent_edit",
         %{conn: conn, project: project} do
      stub_github()
      conn = as(conn, project, :owner)

      Lightning.RaceHelpers.after_first_query(
        "project_repo_connections",
        project.id,
        fn id ->
          Repo.query!(
            "DELETE FROM project_repo_connections WHERE project_id = $1",
            [id]
          )
        end
      )

      conn = delete(conn, repo_connection_url(project.id))

      assert_problem(conn, 409, :concurrent_edit, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
      assert github_calls() == []
    end

    test "a project with no connection is 404", %{conn: conn} do
      project = insert(:project)

      conn =
        conn |> as(project, :owner) |> delete(repo_connection_url(project.id))

      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "deploying from the repo" do
    test "the repo's sync token provisions its project and records the deploy",
         %{conn: conn, project: project, connection: connection} do
      conn =
        conn
        |> assign_bearer(connection.access_token)
        |> post(~p"/api/provision", %{
          "id" => project.id,
          "name" => project.name,
          "workflows" => []
        })

      assert json_response(conn, 201)

      assert %{last_deployed_from_github_at: %DateTime{}} =
               Repo.reload!(connection)
    end

    test "the sync token can't provision another project",
         %{conn: conn, connection: connection} do
      other = insert(:project)

      conn =
        conn
        |> assign_bearer(connection.access_token)
        |> post(~p"/api/provision", %{
          "id" => other.id,
          "name" => other.name,
          "workflows" => []
        })

      assert_problem(conn, 403, :forbidden, [])
      assert %{last_deployed_from_github_at: nil} = Repo.reload!(connection)
    end
  end
end
