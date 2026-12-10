defmodule LightningWeb.API.ProjectMembers.AddingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers
  import Swoosh.TestAssertions

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     project: project}
  end

  describe "adding an existing user" do
    test "an admin adds them with a role, and they are emailed", context do
      %{conn: conn, admin: admin, project: project} = context
      user = insert(:user)

      conn =
        conn
        |> assign_bearer(admin)
        |> put_member(project.id, user.id, %{"role" => "editor"})

      {:ok, member} = Lightning.Projects.get_project_member(project.id, user.id)

      assert json_response(conn, 201) == member_document(project.id, member)
      assert member.role == :editor

      assert_email_sent(fn email ->
        assert email.to == [{"", user.email}] or
                 email.to == [
                   {"#{user.first_name} #{user.last_name}", user.email}
                 ]
      end)
    end

    test "with notify false, they are not emailed", context do
      %{conn: conn, owner: owner, project: project} = context
      user = insert(:user)

      conn
      |> assign_bearer(owner)
      |> put_member(project.id, user.id, %{"role" => "viewer", "notify" => false})
      |> json_response(201)

      assert role_of(project.id, user.id) == :viewer
      assert_no_email_sent()
    end

    test "the service account with projects:write may add", context do
      %{conn: conn, project: project} = context
      user = insert(:user)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_member(project.id, user.id, %{"role" => "admin"})
      |> json_response(201)

      assert role_of(project.id, user.id) == :admin
    end

    test "can't be added as owner, and the body's other problems come too",
         context do
      %{conn: conn, admin: admin, project: project} = context
      user = insert(:user)

      for {body, entries} <- [
            {%{"role" => "owner"},
             [
               %{
                 "pointer" => "#/role",
                 "code" => "one_owner",
                 "detail" =>
                   "a project has exactly one owner, and this route doesn't transfer ownership"
               }
             ]},
            {%{"role" => "boss", "colour" => "red"},
             [
               %{
                 "pointer" => "#/role",
                 "code" => "invalid",
                 "detail" => "is invalid"
               },
               %{
                 "pointer" => "#/colour",
                 "code" => "unknown_key",
                 "detail" => "is not a key this route accepts"
               }
             ]},
            {%{},
             [
               %{
                 "pointer" => "#/role",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]}
          ] do
        conn
        |> assign_bearer(admin)
        |> put_member(project.id, user.id, body)
        |> assert_problem(422, :invalid, entries)
      end

      assert role_of(project.id, user.id) == nil
    end

    test "a plan with no seat refuses", context do
      %{conn: conn, admin: admin, project: project} = context
      user = insert(:user)

      for reason <- [:too_many_users, :exceeds_limit] do
        Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
          %{type: :new_user}, _context ->
            {:error, reason, %Lightning.Extensions.Message{text: "no seats"}}

          _action, _context ->
            :ok
        end)

        conn
        |> assign_bearer(admin)
        |> put_member(project.id, user.id, %{"role" => "viewer"})
        |> assert_problem(402, :exceeds_limit, [])
      end

      assert role_of(project.id, user.id) == nil
    end
  end

  describe "changing a member's role" do
    test "a superuser changes it", context do
      %{conn: conn, project: project} = context
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :viewer)
      superuser = insert(:user, role: :superuser)

      conn =
        conn
        |> assign_bearer(superuser)
        |> put_member(project.id, member.id, %{"role" => "admin"})

      {:ok, updated} =
        Lightning.Projects.get_project_member(project.id, member.id)

      assert updated.role == :admin
      assert json_response(conn, 200) == member_document(project.id, updated)
    end

    test "the project's owner and admins may not change a role", context do
      %{conn: conn, owner: owner, admin: admin, project: project} = context
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :viewer)

      for caller <- [owner, admin] do
        conn
        |> assign_bearer(caller)
        |> put_member(project.id, member.id, %{"role" => "editor"})
        |> assert_problem(403, :forbidden, [])
      end

      assert role_of(project.id, member.id) == :viewer
    end

    test "the same role again changes nothing and answers 200", context do
      %{conn: conn, admin: admin, project: project} = context
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :viewer)

      conn
      |> assign_bearer(admin)
      |> put_member(project.id, member.id, %{"role" => "viewer"})
      |> json_response(200)

      assert role_of(project.id, member.id) == :viewer
    end

    test "the owner's role can't change, and no one becomes owner", context do
      %{conn: conn, owner: owner, admin: admin, project: project} = context
      superuser = insert(:user, role: :superuser)

      entry = %{
        "pointer" => "#/role",
        "code" => "one_owner",
        "detail" =>
          "a project has exactly one owner, and this route doesn't transfer ownership"
      }

      for {user_id, role} <- [{owner.id, "admin"}, {admin.id, "owner"}] do
        conn
        |> assign_bearer(superuser)
        |> put_member(project.id, user_id, %{"role" => role})
        |> assert_problem(422, :invalid, [entry])
      end

      assert role_of(project.id, owner.id) == :owner
      assert role_of(project.id, admin.id) == :admin
    end
  end
end
