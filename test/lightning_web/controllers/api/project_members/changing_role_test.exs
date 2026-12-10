defmodule LightningWeb.API.ProjectMembers.ChangingRoleTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.ApiMembersHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)
    editor = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     editor: editor,
     project: project}
  end

  describe "changing a role" do
    test "a superuser who isn't a member changes a member's role, answering 200 with the member and an audit event",
         %{conn: conn, editor: editor, project: project} do
      superuser = insert(:user, role: :superuser)

      conn =
        conn
        |> with_pat(superuser)
        |> put_member(project.id, editor.id, %{"role" => "admin"})

      row =
        Lightning.Repo.get_by!(Lightning.Projects.ProjectUser,
          project_id: project.id,
          user_id: editor.id
        )

      assert json_response(conn, 200) == %{
               "data" => member_resource(row, editor),
               "included" => []
             }

      assert row.role == :admin

      assert [event] =
               Lightning.Repo.all(Lightning.Auditing.Audit)
               |> Enum.filter(&(&1.event == "collaborator_role_changed"))

      assert event.actor_id == superuser.id
    end

    test "sending the same role twice changes nothing", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      superuser = insert(:user, role: :superuser)

      for _ <- 1..2 do
        conn
        |> with_pat(superuser)
        |> put_member(project.id, editor.id, %{"role" => "viewer"})
        |> json_response(200)
      end

      events =
        Lightning.Repo.all(Lightning.Auditing.Audit)
        |> Enum.filter(&(&1.event == "collaborator_role_changed"))

      assert length(events) == 1
      assert role_of(project.id, editor.id) == :viewer
    end

    test "the service account changes a role", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_member(project.id, editor.id, %{"role" => "viewer"})
      |> json_response(200)

      assert role_of(project.id, editor.id) == :viewer
    end

    test "a project always keeps exactly one owner: the owner's role can't change, and no one can be made owner",
         %{conn: conn, owner: owner, editor: editor, project: project} do
      superuser = insert(:user, role: :superuser)

      for {user, role, detail} <- [
            {owner, "admin",
             "can't change the owner's role: a project has exactly one owner"},
            {editor, "owner", "can't be owner: a project has exactly one"}
          ] do
        conn
        |> with_pat(superuser)
        |> put_member(project.id, user.id, %{"role" => role})
        |> assert_problem(422, :invalid, [
          %{"pointer" => "#/role", "code" => "one_owner", "detail" => detail}
        ])
      end

      assert role_of(project.id, owner.id) == :owner
      assert role_of(project.id, editor.id) == :editor
    end
  end

  describe "who may change a role" do
    test "the project's owner and admins can't change roles: 403",
         %{
           conn: conn,
           owner: owner,
           admin: admin,
           editor: editor,
           project: project
         } do
      for caller <- [owner, admin] do
        conn
        |> with_pat(caller)
        |> put_member(project.id, editor.id, %{"role" => "viewer"})
        |> assert_problem(403, :forbidden, [])
      end

      assert role_of(project.id, editor.id) == :editor
    end

    test "an editor or a stranger is refused 403 whether or not the user exists",
         %{conn: conn, editor: editor, project: project} do
      for caller <- [editor, insert(:user)],
          user_id <- [editor.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> put_member(project.id, user_id, %{"role" => "viewer"})
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a superuser hears 404 for a project that doesn't exist, and 409 for one scheduled for deletion",
         %{conn: conn, editor: editor} do
      superuser = insert(:user, role: :superuser)
      scheduled = scheduled_project([%{user: editor, role: :editor}])

      conn
      |> with_pat(superuser)
      |> put_member(Ecto.UUID.generate(), editor.id, %{"role" => "viewer"})
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(superuser)
      |> put_member(scheduled.id, editor.id, %{"role" => "viewer"})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
