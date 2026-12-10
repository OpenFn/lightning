defmodule LightningWeb.API.V3.RepoConnection.ConnectingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup %{conn: conn} do
    project = insert(:project)
    admin = github_member(project, :admin)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> as_person(admin)

    {:ok, conn: conn, project: project, admin: admin}
  end

  defp put_connection(conn, project, attributes \\ %{}) do
    json_body(
      conn,
      :put,
      ~p"/api/v3/projects/#{project.id}/repo_connection",
      connection_document(attributes)
    )
  end

  defp github_calls do
    receive do
      {:github, method, path} -> [{method, path} | github_calls()]
    after
      0 -> []
    end
  end

  defp entry(pointer, code, detail),
    do: %{"pointer" => pointer, "code" => code, "detail" => detail}

  describe "connecting" do
    test "creates the connection, adds the deploy setup and pushes the project",
         %{conn: conn, project: project} do
      stub_github()

      conn = put_connection(conn, project)

      body = json_response(conn, 201)
      rc = Repo.get_by!(ProjectRepoConnection, project_id: project.id)

      assert %{
               "data" => %{
                 "type" => "repo_connections",
                 "id" => id,
                 "attributes" => %{
                   "repo" => "someaccount/somerepo",
                   "branch" => "main",
                   "github_installation_id" => "1234",
                   "verified" => true,
                   "problems" => []
                 }
               }
             } = body

      assert id == rc.id
      calls = github_calls()

      secret = "OPENFN_#{String.replace(project.id, "-", "_")}_API_KEY"

      assert {:put, "repos/someaccount/somerepo/actions/secrets/#{secret}"} in calls

      # the first sync pushes the project to the repo
      assert {:post,
              "repos/someaccount/somerepo/actions/workflows/openfn-pull.yml/dispatches"} in calls
    end

    test "with sync_direction deploy, imports the repo and pushes nothing", %{
      conn: conn,
      project: project
    } do
      stub_github()

      conn =
        put_connection(conn, project, %{
          "sync_direction" => "deploy",
          "config_path" => "./config.json"
        })

      assert %{"data" => %{"attributes" => %{"config_path" => "./config.json"}}} =
               json_response(conn, 201)

      refute Enum.any?(github_calls(), fn {_method, path} ->
               String.ends_with?(path, "/dispatches")
             end)
    end

    test "a sandbox connects only the sandbox", %{
      conn: conn,
      project: parent,
      admin: admin
    } do
      sandbox = insert(:project, parent: parent)
      insert(:project_user, project: sandbox, user: admin, role: :admin)
      stub_github()

      conn = put_connection(conn, sandbox)

      assert json_response(conn, 201)
      assert Repo.get_by(ProjectRepoConnection, project_id: sandbox.id)
      refute Repo.get_by(ProjectRepoConnection, project_id: parent.id)
    end

    test "a branch another project in the sandbox tree uses is refused", %{
      conn: conn,
      project: parent,
      admin: admin
    } do
      sandbox = insert(:project, parent: parent)
      insert(:project_user, project: sandbox, user: admin, role: :admin)

      insert(:project_repo_connection,
        project: parent,
        repo: "someaccount/somerepo",
        branch: "main"
      )

      stub_github()

      conn = put_connection(conn, sandbox)

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/data/attributes/branch",
          "tree_branch_conflict",
          "this branch is already linked to another project in the same project family; use a different branch"
        )
      ])

      refute Repo.get_by(ProjectRepoConnection, project_id: sandbox.id)
      assert github_calls() == []
    end

    test "a body with missing, wrong and unknown fields is refused together",
         %{conn: conn, project: project} do
      conn =
        json_body(
          conn,
          :put,
          ~p"/api/v3/projects/#{project.id}/repo_connection",
          %{
            "data" => %{
              "type" => "repo_connections",
              "attributes" => %{
                "repo" => "not-a-repo",
                "sync_direction" => "sideways",
                "colour" => "red"
              }
            }
          }
        )

      assert_problem(conn, 422, :invalid, [
        entry("#/data/attributes/colour", "unknown_key", "is not accepted"),
        entry("#/data/attributes/branch", "required", "can't be blank"),
        entry(
          "#/data/attributes/github_installation_id",
          "required",
          "can't be blank"
        ),
        entry("#/data/attributes/repo", "format", "must be owner/name"),
        entry("#/data/attributes/sync_direction", "not_allowed", "is invalid")
      ])
    end

    test "deploy without a config path is refused", %{
      conn: conn,
      project: project
    } do
      stub_github()

      conn = put_connection(conn, project, %{"sync_direction" => "deploy"})

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/data/attributes/config_path",
          "required",
          "you must specify a path to an existing config file"
        )
      ])
    end

    test "a person without a GitHub account connected is refused", %{
      conn: conn,
      project: project
    } do
      user = insert(:user)
      insert(:project_user, project: project, user: user, role: :owner)

      conn =
        conn
        |> delete_req_header("authorization")
        |> as_person(user)
        |> put_connection(project)

      assert_problem(conn, 403, :forbidden, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "GitHub refusing saves nothing", %{conn: conn, project: project} do
      stub_github(down: true)

      conn = put_connection(conn, project)

      assert_problem(conn, 503, :service_unavailable, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "a plan without GitHub sync is refused", %{conn: conn, project: project} do
      for reason <- [:exceeds_limit, :github_not_in_plan] do
        Mox.expect(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
          %{type: :github_sync}, _context ->
            {:error, reason, %Lightning.Extensions.Message{text: "upgrade"}}
        end)

        stub_github()

        conn = put_connection(conn, project)

        assert_problem(conn, 402, :exceeds_limit, [])
        refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
      end
    end
  end

  describe "reconnecting" do
    test "keeps the repo and branch and replaces the deploy setup", %{
      conn: conn,
      project: project
    } do
      rc =
        insert(:project_repo_connection,
          project: project,
          repo: "someaccount/somerepo",
          branch: "main",
          github_installation_id: "1234"
        )

      stub_github()

      conn = put_connection(conn, project, %{"sync_direction" => "pull"})

      assert %{"data" => %{"id" => id, "attributes" => %{"branch" => "main"}}} =
               json_response(conn, 200)

      assert id == rc.id
      calls = github_calls()

      assert {:post, "repos/someaccount/somerepo/git/commits"} in calls
      assert {:post, "repos/someaccount/somerepo/git/refs/heads/main"} in calls
      assert Repo.aggregate(ProjectRepoConnection, :count) == 1
    end

    test "can't move the connection to another repo or branch", %{
      conn: conn,
      project: project
    } do
      insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

      conn =
        put_connection(conn, project, %{
          "repo" => "someaccount/other",
          "branch" => "dev"
        })

      detail = "can't change when reconnecting; disconnect first"

      assert_problem(conn, 422, :invalid, [
        entry("#/data/attributes/repo", "not_allowed", detail),
        entry("#/data/attributes/branch", "not_allowed", detail)
      ])
    end
  end
end
