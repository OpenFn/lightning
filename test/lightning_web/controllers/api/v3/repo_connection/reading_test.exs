defmodule LightningWeb.API.V3.RepoConnection.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    project = insert(:project)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"), project: project}
  end

  defp connected(project, attrs \\ []) do
    insert(
      :project_repo_connection,
      [
        project: project,
        repo: "someaccount/somerepo",
        branch: "main",
        github_installation_id: "1234"
      ] ++ attrs
    )
  end

  defp expected(project, rc, attrs) do
    %{
      "data" => %{
        "type" => "repo_connections",
        "id" => rc.id,
        "attributes" =>
          Map.merge(
            %{
              "repo" => "someaccount/somerepo",
              "branch" => "main",
              "github_installation_id" => "1234",
              "config_path" => "./openfn-#{project.id}-config.json",
              "verified" => true,
              "problems" => [],
              "last_synced_at" => nil,
              "last_deployed_at" => nil,
              "inserted_at" => DateTime.to_iso8601(rc.inserted_at),
              "updated_at" => DateTime.to_iso8601(rc.updated_at)
            },
            attrs
          ),
        "relationships" => %{},
        "links" => %{
          "self" =>
            LightningWeb.Endpoint.url() <>
              "/api/v3/projects/#{project.id}/repo_connection"
        }
      }
    }
  end

  describe "reading a project's repo connection" do
    test "a viewer sees the connection, checked against the repo", %{
      conn: conn,
      project: project
    } do
      rc = connected(project)
      stub_github()

      conn =
        conn
        |> as_person(github_member(project, :viewer))
        |> get(~p"/api/v3/projects/#{project.id}/repo_connection")

      assert json_response(conn, 200) == expected(project, rc, %{})
    end

    test "shows when it last synced in each direction", %{
      conn: conn,
      project: project
    } do
      synced = ~U[2026-12-01 10:00:00.000000Z]
      deployed = ~U[2026-12-02 11:00:00.000000Z]
      rc = connected(project, last_synced_at: synced, last_deployed_at: deployed)
      stub_github()

      conn =
        conn
        |> as_person(github_member(project, :viewer))
        |> get(~p"/api/v3/projects/#{project.id}/repo_connection")

      assert json_response(conn, 200) ==
               expected(project, rc, %{
                 "last_synced_at" => "2026-12-01T10:00:00.000000Z",
                 "last_deployed_at" => "2026-12-02T11:00:00.000000Z"
               })
    end

    test "names what is missing from the repo", %{conn: conn, project: project} do
      rc = connected(project)

      for {opts, problem} <-
            [
              [missing: [".github/workflows/openfn-pull.yml"]],
              [missing: [".github/workflows/openfn-#{project.id}-deploy.yml"]],
              [missing: ["openfn-#{project.id}-config.json"]],
              [secret_missing: true],
              [down: true]
            ]
            |> Enum.zip([
              "missing_pull_yml",
              "missing_deploy_yml",
              "missing_config",
              "missing_api_secret",
              "github_unreachable"
            ]) do
        stub_github(opts)

        response =
          conn
          |> as_person(github_member(project, :viewer))
          |> get(~p"/api/v3/projects/#{project.id}/repo_connection")
          |> json_response(200)

        assert response ==
                 expected(project, rc, %{
                   "verified" => false,
                   "problems" => [problem]
                 }),
               "expected #{problem} for #{inspect(opts)}, got #{inspect(response["data"]["attributes"]["problems"])}"
      end
    end

    test "a project with no connection is not found", %{
      conn: conn,
      project: project
    } do
      conn =
        conn
        |> as_person(github_member(project, :viewer))
        |> get(~p"/api/v3/projects/#{project.id}/repo_connection")

      assert_problem(conn, 404, :not_found, [])
    end
  end
end
