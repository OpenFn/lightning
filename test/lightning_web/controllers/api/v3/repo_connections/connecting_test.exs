defmodule LightningWeb.API.V3.RepoConnections.ConnectingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Mox
  import Lightning.GithubHelpers, only: [set_valid_github_oauth_token!: 1]

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup :verify_on_exit!

  setup %{conn: conn} do
    user = insert(:user) |> set_valid_github_oauth_token!() |> Repo.reload!()
    project = insert(:project, project_users: [%{user: user, role: :admin}])

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> assign_bearer(user)

    %{conn: conn, user: user, project: project}
  end

  defp put_connection(conn, project, attributes),
    do:
      put(conn, repo_connection_url(project.id), connection_document(attributes))

  @attributes %{
    "github_installation_id" => "1234",
    "repo" => "openfn/malaria",
    "branch" => "main"
  }

  describe "connecting" do
    test "connects, writes the deploy setup to the repo and pushes the project",
         %{conn: conn, project: project} do
      stub_github()

      conn = put_connection(conn, project, @attributes)

      connection = Repo.get_by!(ProjectRepoConnection, project_id: project.id)
      url = endpoint_url(repo_connection_url(project.id))

      assert json_response(conn, 201) == %{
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
                   "last_synced_to_github_at" =>
                     DateTime.to_iso8601(connection.last_synced_to_github_at),
                   "last_deployed_from_github_at" => nil,
                   "inserted_at" => DateTime.to_iso8601(connection.inserted_at),
                   "updated_at" => DateTime.to_iso8601(connection.updated_at)
                 },
                 "relationships" => %{
                   "project" => %{
                     "data" => %{"type" => "projects", "id" => project.id}
                   }
                 },
                 "links" => %{"self" => url}
               }
             }

      calls = github_calls()
      secret = api_secret_name(project.id)

      # The deploy setup: the secret and the branch's workflow and config,
      # then a sync that pushes the project, since `pull` is the default.
      assert {:put, "/repos/openfn/malaria/actions/secrets/#{secret}"} in calls
      assert {:post, "/repos/openfn/malaria/git/refs/heads/main"} in calls

      assert {:post,
              "/repos/openfn/malaria/actions/workflows/openfn-pull.yml/dispatches"} in calls
    end

    test "with sync_direction deploy, imports from the repo instead of pushing",
         %{conn: conn, project: project} do
      stub_github()

      conn =
        put_connection(
          conn,
          project,
          Map.merge(@attributes, %{
            "sync_direction" => "deploy",
            "config_path" => "projects/malaria.json"
          })
        )

      assert %{"data" => %{"attributes" => attributes}} =
               json_response(conn, 201)

      assert %{
               "config_path" => "projects/malaria.json",
               "last_synced_to_github_at" => nil
             } = attributes

      refute {:post,
              "/repos/openfn/malaria/actions/workflows/openfn-pull.yml/dispatches"} in github_calls()
    end

    test "refuses deploy without a config path, and missing repo fields, in one 422",
         %{conn: conn, project: project} do
      stub_github()

      conn =
        put_connection(conn, project, %{
          "github_installation_id" => "1234",
          "sync_direction" => "deploy"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/repo",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/data/attributes/branch",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      conn =
        put_connection(
          conn,
          project,
          Map.put(@attributes, "sync_direction", "deploy")
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/config_path",
          "code" => "required",
          "detail" => "you must specify a path to an existing config file"
        }
      ])

      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "refuses an installation the caller's GitHub account can't reach",
         %{conn: conn, project: project} do
      stub_github(installations: ["9999"])

      conn = put_connection(conn, project, @attributes)

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/github_installation_id",
          "code" => "no_access",
          "detail" => "is not an installation your GitHub account can reach"
        }
      ])

      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "a caller without a GitHub account connected can't reach any installation",
         %{project: project} do
      stub_github()
      user = insert(:user)
      insert(:project_user, project: project, user: user, role: :owner)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> assign_bearer(user)
        |> put_connection(project, @attributes)

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/github_installation_id",
          "code" => "no_access",
          "detail" => "is not an installation your GitHub account can reach"
        }
      ])
    end

    test "answers 503 and saves nothing when GitHub refuses the writes",
         %{conn: conn, project: project, user: user} do
      # The installation check passes, then every write fails.
      Mox.stub(Lightning.Tesla.Mock, :call, fn
        %{url: "https://api.github.com/user/installations"}, _opts ->
          {:ok,
           %Tesla.Env{
             status: 200,
             body: %{"installations" => [%{"id" => "1234"}]}
           }}

        _env, _opts ->
          {:error, :econnrefused}
      end)

      _ = user
      conn = put_connection(conn, project, @attributes)

      assert_problem(conn, 503, :service_unavailable, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end
  end

  describe "connecting a sandbox" do
    setup %{project: parent, user: user} do
      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: user, role: :admin}]
        )

      %{sandbox: sandbox, parent: parent}
    end

    test "connects only the sandbox", %{
      conn: conn,
      sandbox: sandbox,
      parent: parent
    } do
      stub_github()

      conn = put_connection(conn, sandbox, @attributes)

      assert json_response(conn, 201)
      assert Repo.get_by(ProjectRepoConnection, project_id: sandbox.id)
      refute Repo.get_by(ProjectRepoConnection, project_id: parent.id)
    end

    test "refuses a branch another project in the tree is connected to",
         %{conn: conn, sandbox: sandbox, parent: parent} do
      stub_github()

      insert(:project_repo_connection,
        project: parent,
        repo: "openfn/malaria",
        branch: "main",
        github_installation_id: "1234"
      )

      conn = put_connection(conn, sandbox, @attributes)

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/branch",
          "code" => "tree_branch_conflict",
          "detail" =>
            "this branch is already linked to another project in the same project family; use a different branch"
        }
      ])

      refute Repo.get_by(ProjectRepoConnection, project_id: sandbox.id)
    end
  end

  describe "reconnecting" do
    setup %{project: project} do
      connection =
        insert(:project_repo_connection,
          project: project,
          repo: "openfn/malaria",
          branch: "main",
          github_installation_id: "1234"
        )

      %{connection: connection}
    end

    test "keeps the repo and branch and writes the deploy setup again",
         %{conn: conn, project: project, connection: connection} do
      stub_github()

      conn = put_connection(conn, project, %{"sync_direction" => "pull"})

      assert %{
               "data" => %{
                 "id" => id,
                 "attributes" => %{
                   "repo" => "openfn/malaria",
                   "branch" => "main"
                 }
               }
             } = json_response(conn, 200)

      assert id == connection.id
      calls = github_calls()
      secret = api_secret_name(project.id)

      assert {:put, "/repos/openfn/malaria/actions/secrets/#{secret}"} in calls
      assert {:post, "/repos/openfn/malaria/git/refs/heads/main"} in calls

      assert Repo.get_by!(ProjectRepoConnection, project_id: project.id).id ==
               connection.id
    end

    test "sending the same repo, branch and installation is a reconnect",
         %{conn: conn, project: project, connection: connection} do
      stub_github()

      conn = put_connection(conn, project, @attributes)

      assert %{"data" => %{"id" => id}} = json_response(conn, 200)
      assert id == connection.id
    end

    test "refuses a different repo or branch: that is a disconnect and a connect",
         %{conn: conn, project: project} do
      stub_github()

      conn =
        put_connection(conn, project, %{
          @attributes
          | "repo" => "openfn/other",
            "branch" => "dev"
        })

      detail = "can't change on a connected project; disconnect it first"

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/repo",
          "code" => "not_allowed",
          "detail" => detail
        },
        %{
          "pointer" => "#/data/attributes/branch",
          "code" => "not_allowed",
          "detail" => detail
        }
      ])

      assert github_calls() == []
    end
  end
end
