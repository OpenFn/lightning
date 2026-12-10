defmodule LightningWeb.API.V3.RepoConnections.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.RepoConnectionsHelpers

  # Each route, and the lowest role its rule accepts.
  @routes [
    {:read, :viewer},
    {:connect, :admin},
    {:disconnect, :admin},
    {:sync, :editor}
  ]

  @roles [:viewer, :editor, :admin, :owner]

  defp call(conn, :read, id), do: get(conn, connection_path(id))
  defp call(conn, :connect, id), do: put_connection(conn, id, connect_attrs())
  defp call(conn, :disconnect, id), do: delete(conn, connection_path(id))
  defp call(conn, :sync, id), do: sync(conn, id)

  defp refused_roles(lowest),
    do: Enum.take_while(@roles, &(&1 != lowest))

  test "a role below the route's rule, or no standing, is 403 for a real, unknown or malformed project",
       %{conn: conn} do
    for {route, lowest} <- @routes, role <- [:none | refused_roles(lowest)] do
      {project, user} =
        if role == :none do
          {project, _member} = project_with(:owner)
          {project, insert(:user)}
        else
          project_with(role)
        end

      insert(:project_repo_connection, project: project)

      for id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> as(user) |> call(route, id)

        assert conn.status == 403, "#{route} as #{role} on #{id}: #{conn.status}"
        assert_problem(conn, 403, :forbidden, [])
      end
    end
  end

  test "a project whose MFA the caller hasn't set up is 403 on every route", %{
    conn: conn
  } do
    for {route, _lowest} <- @routes do
      {project, owner} = project_with(:owner, requires_mfa: true)
      insert(:project_repo_connection, project: project)

      conn = conn |> as(owner) |> call(route, project.id)

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  test "a project scheduled for deletion is 409 to a permitted caller", %{
    conn: conn
  } do
    for {route, _lowest} <- @routes do
      {project, owner} =
        project_with(:owner, scheduled_deletion: DateTime.utc_now())

      conn = conn |> as(owner) |> call(route, project.id)

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end

  test "the service account is refused every route, holding the grant or not",
       %{conn: conn} do
    project = insert(:project)
    insert(:project_repo_connection, project: project)

    for {route, _lowest} <- @routes do
      {sa_conn, _account} = with_service_account(conn, ["projects:write"])

      conn =
        sa_conn
        |> put_req_header("accept", "application/json")
        |> call(route, project.id)

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  test "a superuser who isn't a member is 404 for an unknown project and 400 for a malformed id",
       %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    for {route, _lowest} <- @routes do
      conn404 = conn |> as(superuser) |> call(route, Ecto.UUID.generate())
      assert_problem(conn404, 404, :not_found, [])

      conn400 = conn |> as(superuser) |> call(route, "not-a-uuid")

      assert_problem(conn400, 400, :invalid_parameter, [
        %{"path" => "project_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end
  end

  test "the GitHub sync token is refused every route", %{conn: conn} do
    project = insert(:project)
    rc = insert(:project_repo_connection, project: project)

    for {route, _lowest} <- @routes do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{rc.access_token}")
        |> call(route, project.id)

      assert_problem(conn, 403, :insufficient_scope, [])
    end
  end

  test "a member reaches the connection and gets 404 when there is none", %{
    conn: conn
  } do
    stub_github_api()

    for {route, lowest} <- @routes, route != :connect do
      {project, user} = project_with(lowest)
      conn = conn |> as(user) |> call(route, project.id)
      assert_problem(conn, 404, :not_found, [])
    end
  end
end
