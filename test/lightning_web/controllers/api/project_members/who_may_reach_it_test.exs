defmodule LightningWeb.API.ProjectMembers.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)
    viewer = insert(:user)
    member = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: viewer, role: :viewer},
          %{user: member, role: :editor}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     viewer: viewer,
     member: member,
     project: project}
  end

  # Every route, as a function of the conn, the project id and a user id.
  defp routes do
    [
      list: fn conn, project_id, _user_id ->
        get(conn, "/api/projects/#{project_id}/members")
      end,
      put: fn conn, project_id, user_id ->
        put_member(conn, project_id, user_id, %{"role" => "viewer"})
      end,
      delete: fn conn, project_id, user_id ->
        delete(conn, "/api/projects/#{project_id}/members/#{user_id}")
      end,
      invite: fn conn, project_id, _user_id ->
        post_invitation(conn, project_id, %{
          "email" => "someone.new@example.com",
          "first_name" => "Some",
          "last_name" => "One",
          "role" => "viewer"
        })
      end
    ]
  end

  defp write_routes, do: Keyword.drop(routes(), [:list])

  test "anyone who isn't a collaborator is refused the same way whatever the ids",
       %{conn: conn, project: project, member: member} do
    outsider = insert(:user)
    superuser = insert(:user, role: :superuser)

    for {caller, routes} <- [
          {outsider, routes()},
          {superuser, Keyword.drop(routes(), [:put])}
        ],
        {name, request} <- routes,
        {project_id, user_id} <- [
          {project.id, member.id},
          {Ecto.UUID.generate(), member.id},
          {"not-a-uuid", "not-a-uuid"}
        ],
        # A superuser learns which projects exist.
        not (caller == superuser and project_id != project.id) do
      conn
      |> assign_bearer(caller)
      |> request.(project_id, user_id)
      |> assert_problem(403, :forbidden, [])
      |> then(fn _ -> {name, project_id} end)
    end
  end

  test "a viewer may list but not write, whatever the user id",
       %{conn: conn, project: project, viewer: viewer, member: member} do
    for {_name, request} <- write_routes(),
        user_id <- [member.id, Ecto.UUID.generate(), "not-a-uuid"] do
      conn
      |> assign_bearer(viewer)
      |> request.(project.id, user_id)
      |> assert_problem(403, :forbidden, [])
    end
  end

  test "a member who hasn't set up MFA the project requires is refused",
       %{conn: conn, member: member} do
    unenrolled = insert(:user, mfa_enabled: false)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: unenrolled, role: :owner}]
      )

    for {_name, request} <- routes() do
      conn
      |> assign_bearer(unenrolled)
      |> request.(project.id, member.id)
      |> assert_problem(403, :forbidden, [])
    end
  end

  test "a project scheduled for deletion is 409 to a member",
       %{conn: conn} do
    owner = insert(:user)
    other = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
        project_users: [
          %{user: owner, role: :owner},
          %{user: other, role: :editor}
        ]
      )

    for {_name, request} <- routes() do
      conn
      |> assign_bearer(owner)
      |> request.(project.id, other.id)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  test "a token without projects:write is refused before anything else",
       %{conn: conn, project: project, member: member} do
    {conn, _account} = with_service_account(conn, ["credentials:write"])

    for {_name, request} <- routes() do
      conn
      |> request.(project.id, member.id)
      |> assert_refused_for_scope("projects:write")
    end
  end

  test "to an admin, a malformed user id is 400 and an unknown one 404",
       %{conn: conn, project: project, admin: admin} do
    for {name, request} <- Keyword.take(routes(), [:put, :delete]) do
      conn
      |> assign_bearer(admin)
      |> request.(project.id, "not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "user_id"})
      ])

      conn
      |> assign_bearer(admin)
      |> request.(project.id, Ecto.UUID.generate())
      |> assert_problem(404, :not_found, [])
      |> then(fn _ -> name end)
    end
  end

  test "to a superuser, an unknown project is 404 and a malformed one 400",
       %{conn: conn, member: member} do
    superuser = insert(:user, role: :superuser)

    for {_name, request} <- routes() do
      conn
      |> assign_bearer(superuser)
      |> request.(Ecto.UUID.generate(), member.id)
      |> assert_problem(404, :not_found, [])

      conn
      |> assign_bearer(superuser)
      |> request.("not-a-uuid", member.id)
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "project_id"})
      ])
    end
  end
end
