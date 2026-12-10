defmodule LightningWeb.API.V3.RepoConnection.DeployingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.ProvisioningHelpers

  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection

  setup %{conn: conn} do
    project = insert(:project)
    rc = insert(:project_repo_connection, project: project)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     project: project,
     rc: rc}
  end

  describe "the repository deploying changes back to its project" do
    test "deploys with its sync token and records when", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      %{body: body} = valid_payload(project.id)

      conn =
        conn
        |> put_bearer(rc.access_token)
        |> post(~p"/api/provision", body)

      assert %{"data" => %{"id" => id, "name" => "test-project"}} =
               json_response(conn, 201)

      assert id == project.id

      assert %ProjectRepoConnection{last_deployed_at: %DateTime{}} =
               Repo.reload!(rc)
    end

    test "can't deploy to any other project", %{conn: conn, rc: rc} do
      other = insert(:project)
      %{body: body} = valid_payload(other.id)

      conn =
        conn
        |> put_bearer(rc.access_token)
        |> post(~p"/api/provision", body)

      assert_problem(conn, 403, :forbidden, [])
      assert %ProjectRepoConnection{last_deployed_at: nil} = Repo.reload!(rc)
    end

    test "a deploy by a person isn't recorded as the repo's", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      user = insert(:user)
      insert(:project_user, project: project, user: user, role: :owner)
      %{body: body} = valid_payload(project.id)

      conn =
        conn
        |> put_bearer(Lightning.Accounts.generate_api_token(user))
        |> post(~p"/api/provision", body)

      assert json_response(conn, 201)
      assert %ProjectRepoConnection{last_deployed_at: nil} = Repo.reload!(rc)
    end

    test "its sync token reaches no repo connection route", %{
      conn: conn,
      project: project,
      rc: rc
    } do
      conn = put_bearer(conn, rc.access_token)

      for {method, path} <- [
            {:get, ~p"/api/v3/projects/#{project.id}/repo_connection"},
            {:put, ~p"/api/v3/projects/#{project.id}/repo_connection"},
            {:delete, ~p"/api/v3/projects/#{project.id}/repo_connection"},
            {:post, ~p"/api/v3/projects/#{project.id}/repo_connection/syncs"}
          ] do
        conn = dispatch(conn, @endpoint, method, path, %{})

        assert_problem(conn, 403, :insufficient_scope, [])
      end
    end
  end
end
