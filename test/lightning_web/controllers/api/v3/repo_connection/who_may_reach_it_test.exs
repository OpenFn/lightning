defmodule LightningWeb.API.V3.RepoConnection.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.GithubSyncHelpers
  import LightningWeb.API.ProblemHelpers

  # Each route, and the roles it admits.
  @routes [
    {:get, "", [:viewer, :editor, :admin, :owner]},
    {:put, "", [:admin, :owner]},
    {:delete, "", [:admin, :owner]},
    {:post, "/syncs", [:editor, :admin, :owner]}
  ]

  setup %{conn: conn} do
    stub_github()
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp request(conn, method, project_id, suffix) do
    json_body(
      conn,
      method,
      "/api/v3/projects/#{project_id}/repo_connection" <> suffix,
      if(method == :put, do: connection_document(), else: %{})
    )
  end

  defp connected_project(attrs \\ []) do
    project = insert(:project, attrs)

    insert(:project_repo_connection,
      project: project,
      repo: "a/b",
      branch: "main"
    )

    project
  end

  describe "who may reach it" do
    test "a role the route doesn't admit is refused the same for any project id",
         %{conn: conn} do
      project = connected_project()

      for {method, suffix, admitted} <- @routes,
          role <- [:viewer, :editor, :admin, :owner] -- admitted,
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        user = github_member(project, role)

        conn = conn |> as_person(user) |> request(method, id, suffix)

        assert_problem(conn, 403, :forbidden, [])
      end
    end

    test "a person with no standing, or short of the project's MFA, is refused",
         %{conn: conn} do
      stranger = github_member(nil, nil)
      short_of_mfa = github_member(nil, nil)
      project = connected_project()

      mfa_project =
        connected_project(
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :owner}]
        )

      for {method, suffix, _admitted} <- @routes,
          {user, id} <- [
            {stranger, project.id},
            {stranger, Ecto.UUID.generate()},
            {stranger, "not-a-uuid"},
            {short_of_mfa, mfa_project.id}
          ] do
        conn = conn |> as_person(user) |> request(method, id, suffix)

        assert_problem(conn, 403, :forbidden, [])
      end
    end

    test "the service account is refused, whatever the project id", %{
      conn: conn
    } do
      project = connected_project()
      {conn, _account} = with_service_account(conn, ["projects:write"])

      for {method, suffix, _admitted} <- @routes,
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = request(conn, method, id, suffix)

        assert_problem(conn, 403, :forbidden, [])
      end
    end

    test "a token without projects:write is refused naming the grant", %{
      conn: conn
    } do
      project = connected_project()
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      for {method, suffix, _admitted} <- @routes do
        conn = request(conn, method, project.id, suffix)

        assert_problem(conn, 403, :insufficient_scope, [])

        assert get_resp_header(conn, "www-authenticate") == [
                 ~s(Bearer error="insufficient_scope", scope="projects:write")
               ]
      end
    end

    test "a superuser who isn't a member is refused a project, and told which don't exist",
         %{conn: conn} do
      project = connected_project()
      superuser = insert(:user, role: :superuser)

      for {method, suffix, _admitted} <- @routes,
          {id, status, code, entries} <- [
            {project.id, 403, :forbidden, []},
            {Ecto.UUID.generate(), 404, :not_found, []},
            {"not-a-uuid", 400, :invalid_parameter,
             [
               %{
                 "path" => "project_id",
                 "code" => "type",
                 "detail" => "is not a UUID"
               }
             ]}
          ] do
        conn = conn |> as_person(superuser) |> request(method, id, suffix)

        assert_problem(conn, status, code, entries)
      end
    end

    test "a support user with no membership may read and sync, but not connect or disconnect",
         %{conn: conn} do
      project = connected_project(allow_support_access: true)
      support = insert(:user, support_user: true)

      for {method, suffix, expected} <- [
            {:get, "", 200},
            {:post, "/syncs", 202},
            {:put, "", 403},
            {:delete, "", 403}
          ] do
        conn = conn |> as_person(support) |> request(method, project.id, suffix)

        assert conn.status == expected, "#{method} #{suffix}: #{conn.status}"
      end
    end

    test "a project scheduled for deletion answers 409 to anyone the route admits",
         %{conn: conn} do
      project =
        connected_project(
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      owner = github_member(project, :owner)

      for {method, suffix, _admitted} <- @routes do
        conn = conn |> as_person(owner) |> request(method, project.id, suffix)

        assert_problem(conn, 409, :scheduled_for_deletion, [])
      end
    end
  end
end
