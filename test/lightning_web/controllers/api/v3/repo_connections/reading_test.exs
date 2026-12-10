defmodule LightningWeb.API.V3.RepoConnections.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  setup :verify_on_exit!

  defp verify_on_exit!(context), do: Mox.verify_on_exit!(context)

  describe "reading a connection" do
    test "a viewer sees the repo, its health and when it last synced each way",
         %{conn: conn} do
      {project, viewer} = project_with(:viewer)
      synced = ~U[2026-12-01 10:00:00.000000Z]
      deployed = ~U[2026-12-02 11:00:00.000000Z]

      rc =
        insert(:project_repo_connection,
          project: project,
          repo: "someaccount/somerepo",
          branch: "main",
          github_installation_id: "1234",
          last_synced_at: synced,
          last_deployed_at: deployed
        )

      stub_github_api()

      conn = conn |> as(viewer) |> get(connection_path(project.id))
      self = LightningWeb.Endpoint.url() <> connection_path(project.id)

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "repo_connections",
                 "id" => rc.id,
                 "attributes" => %{
                   "repo" => "someaccount/somerepo",
                   "branch" => "main",
                   "github_installation_id" => "1234",
                   "config_path" => "./openfn-#{project.id}-config.json",
                   "verified" => true,
                   "problems" => [],
                   "last_synced_at" => "2026-12-01T10:00:00.000000Z",
                   "last_deployed_at" => "2026-12-02T11:00:00.000000Z",
                   "inserted_at" => DateTime.to_iso8601(rc.inserted_at),
                   "updated_at" => DateTime.to_iso8601(rc.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{"self" => self}
               },
               "links" => %{"self" => self}
             }
    end

    test "lists everything the repo is missing, not just the first", %{
      conn: conn
    } do
      {project, viewer} = project_with(:viewer)
      insert(:project_repo_connection, project: project)
      stub_github_api(missing: [:deploy_yml, :api_secret])

      body =
        conn
        |> as(viewer)
        |> get(connection_path(project.id))
        |> json_response(200)

      assert body["data"]["attributes"]["verified"] == false

      assert body["data"]["attributes"]["problems"] == [
               "missing_deploy_yml",
               "missing_api_secret"
             ]
    end

    test "GitHub being unreachable doesn't fail the read", %{conn: conn} do
      {project, viewer} = project_with(:viewer)
      insert(:project_repo_connection, project: project)
      stub_github_api(unreachable: true)

      body =
        conn
        |> as(viewer)
        |> get(connection_path(project.id))
        |> json_response(200)

      assert %{"verified" => false, "problems" => ["github_unreachable"]} =
               body["data"]["attributes"]
    end

    test "a project with no connection answers 404", %{conn: conn} do
      {project, viewer} = project_with(:viewer)

      conn = conn |> as(viewer) |> get(connection_path(project.id))

      assert_problem(conn, 404, :not_found, [])
    end

    test "never synced shows null times", %{conn: conn} do
      {project, viewer} = project_with(:viewer)
      insert(:project_repo_connection, project: project)
      stub_github_api()

      body =
        conn
        |> as(viewer)
        |> get(connection_path(project.id))
        |> json_response(200)

      assert %{"last_synced_at" => nil, "last_deployed_at" => nil} =
               body["data"]["attributes"]
    end
  end
end
