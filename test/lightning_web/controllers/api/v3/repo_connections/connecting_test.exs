defmodule LightningWeb.API.V3.RepoConnections.ConnectingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  defp entry(pointer, code, detail),
    do: %{"pointer" => pointer, "code" => code, "detail" => detail}

  defp writes(method, suffix) do
    receive_all()
    |> Enum.filter(fn {m, url} ->
      m == method and String.ends_with?(url, suffix)
    end)
  end

  defp receive_all(acc \\ []) do
    receive do
      {:github, method, url} -> receive_all([{method, url} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "connecting" do
    test "an admin connects, adding the deploy setup to the repo and pushing the project",
         %{conn: conn} do
      {project, admin} = project_with(:admin)
      stub_github_api()

      conn = conn |> as(admin) |> put_connection(project.id, connect_attrs())

      assert %{"data" => %{"type" => "repo_connections", "attributes" => attrs}} =
               json_response(conn, 201)

      assert %{
               "repo" => "someaccount/somerepo",
               "branch" => "main",
               "github_installation_id" => "1234",
               "verified" => true,
               "problems" => []
             } = attrs

      # pushing to the repo set a sync time
      assert attrs["last_synced_at"]

      rc = Repo.get_by!(ProjectRepoConnection, project_id: project.id)
      secret = "OPENFN_#{String.replace(project.id, "-", "_")}_API_KEY"

      calls = receive_all()

      assert {:put,
              "https://api.github.com/repos/someaccount/somerepo/actions/secrets/#{secret}"} in calls

      assert Enum.any?(calls, fn {m, url} ->
               m == :post and String.ends_with?(url, "/dispatches")
             end)

      assert rc.access_token
    end

    test "choosing deploy imports the repo instead of pushing the project", %{
      conn: conn
    } do
      {project, admin} = project_with(:owner)
      stub_github_api()

      conn =
        conn
        |> as(admin)
        |> put_connection(
          project.id,
          connect_attrs(%{
            "sync_direction" => "deploy",
            "config_path" => "./config.json"
          })
        )

      assert json_response(conn, 201)["data"]["attributes"]["last_synced_at"] ==
               nil

      assert writes(:post, "/dispatches") == []
    end

    test "deploy without a config path is refused", %{conn: conn} do
      {project, admin} = project_with(:admin)
      stub_github_api()

      conn =
        conn
        |> as(admin)
        |> put_connection(
          project.id,
          connect_attrs(%{"sync_direction" => "deploy"})
        )

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/data/attributes/config_path",
          "required",
          "you must specify a path to an existing config file"
        )
      ])

      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "missing fields and unknown keys are reported together", %{conn: conn} do
      {project, admin} = project_with(:admin)
      stub_github_api()

      conn =
        conn
        |> as(admin)
        |> put_connection(project.id, %{"repo" => "a/b", "colour" => "red"})

      assert conn.status == 422
      body = json_response(conn, 422)
      pointers = Enum.map(body["errors"], &{&1["pointer"], &1["code"]})

      assert {"#/data/attributes/colour", "unknown_key"} in pointers
      assert {"#/data/attributes/branch", "required"} in pointers
      assert {"#/data/attributes/github_installation_id", "required"} in pointers
    end

    test "connecting a sandbox connects the sandbox only", %{conn: conn} do
      {parent, admin} = project_with(:admin)

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: admin, role: :admin}]
        )

      stub_github_api()

      conn = conn |> as(admin) |> put_connection(sandbox.id, connect_attrs())

      assert json_response(conn, 201)
      assert Repo.get_by(ProjectRepoConnection, project_id: sandbox.id)
      refute Repo.get_by(ProjectRepoConnection, project_id: parent.id)
    end

    test "a branch already connected elsewhere in the sandbox tree is refused",
         %{conn: conn} do
      {parent, admin} = project_with(:admin)

      insert(:project_repo_connection,
        project: parent,
        repo: "someaccount/somerepo",
        branch: "main"
      )

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: admin, role: :admin}]
        )

      stub_github_api()

      conn = conn |> as(admin) |> put_connection(sandbox.id, connect_attrs())

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/data/attributes/branch",
          "tree_branch_conflict",
          "this branch is already linked to another project in the same project family; use a different branch"
        )
      ])
    end

    test "a person who hasn't connected GitHub is refused", %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      conn = conn |> as(admin) |> put_connection(project.id, connect_attrs())

      assert_problem(conn, 403, :forbidden, [])
    end

    test "GitHub refusing saves nothing and answers 503", %{conn: conn} do
      {project, admin} = project_with(:admin)
      stub_github_api(unreachable: true)

      conn = conn |> as(admin) |> put_connection(project.id, connect_attrs())

      assert_problem(conn, 503, :service_unavailable, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end

    test "a plan without GitHub sync answers 402", %{conn: conn} do
      {project, admin} = project_with(:admin)
      stub_github_api()

      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :github_sync}, _ctx ->
          {:error, :too_many_runs,
           %Lightning.Extensions.Message{text: "GitHub sync isn't in your plan"}}

        _action, _ctx ->
          :ok
      end)

      conn = conn |> as(admin) |> put_connection(project.id, connect_attrs())

      assert_problem(conn, 402, :exceeds_limit, [])
      refute Repo.get_by(ProjectRepoConnection, project_id: project.id)
    end
  end

  describe "reconnecting" do
    test "keeps the repo and branch and writes the deploy setup again", %{
      conn: conn
    } do
      {project, admin} = project_with(:admin)

      rc =
        insert(:project_repo_connection,
          project: project,
          repo: "someaccount/somerepo",
          branch: "main",
          github_installation_id: "1234"
        )

      stub_github_api()

      conn =
        conn
        |> as(admin)
        |> put_connection(project.id, %{"sync_direction" => "pull"})

      assert %{"id" => id, "attributes" => attrs} =
               json_response(conn, 200)["data"]

      assert id == rc.id
      assert %{"repo" => "someaccount/somerepo", "branch" => "main"} = attrs

      calls = receive_all()

      assert Enum.any?(calls, fn {m, url} ->
               m == :put and String.contains?(url, "/actions/secrets/")
             end)

      assert Enum.any?(calls, fn {m, url} ->
               m == :post and String.ends_with?(url, "/git/blobs")
             end)

      assert Repo.aggregate(ProjectRepoConnection, :count) == 1
    end

    test "naming a different repo or branch is refused; disconnect first", %{
      conn: conn
    } do
      {project, admin} = project_with(:admin)

      insert(:project_repo_connection,
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      )

      stub_github_api()

      conn =
        conn
        |> as(admin)
        |> put_connection(project.id, connect_attrs(%{"branch" => "other"}))

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/data/attributes/branch",
          "not_allowed",
          "can't change on a reconnect; disconnect first"
        )
      ])
    end
  end
end
