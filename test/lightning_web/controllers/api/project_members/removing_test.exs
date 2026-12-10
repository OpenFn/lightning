defmodule LightningWeb.API.ProjectMembers.RemovingTest do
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

  defp remove(conn, caller, project_id, user_id) do
    conn
    |> with_pat(caller)
    |> delete("/api/projects/#{project_id}/members/#{user_id}")
  end

  describe "removing a member" do
    test "an admin removes a member, answering 204, and the member's credentials are unlinked from the project",
         %{conn: conn, admin: admin, editor: editor, project: project} do
      credential = insert(:credential, user: editor)

      project_credential =
        insert(:project_credential, project: project, credential: credential)

      other_project = insert(:project, project_users: [%{user: editor}])

      elsewhere =
        insert(:project_credential,
          project: other_project,
          credential: credential
        )

      conn = remove(conn, admin, project.id, editor.id)

      assert response(conn, 204) == ""
      assert role_of(project.id, editor.id) == nil
      refute Lightning.Repo.reload(project_credential)
      assert Lightning.Repo.reload(elsewhere)
      assert Lightning.Repo.reload(credential)
    end

    test "the service account removes a member", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> delete(~p"/api/projects/#{project.id}/members/#{editor.id}")
      |> response(204)

      assert role_of(project.id, editor.id) == nil
    end

    test "the owner can't be removed, nor can an admin remove themself",
         %{conn: conn, owner: owner, admin: admin, project: project} do
      for {caller, user, code, detail} <- [
            {admin, owner, "one_owner",
             "is the project's owner, who can't be removed"},
            {owner, owner, "one_owner",
             "is the project's owner, who can't be removed"},
            {admin, admin, "not_allowed",
             "can't be removed by you from this project"}
          ] do
        conn
        |> remove(caller, project.id, user.id)
        |> assert_problem(422, :invalid, [
          %{"path" => "user_id", "code" => code, "detail" => detail}
        ])
      end

      assert role_of(project.id, owner.id) == :owner
      assert role_of(project.id, admin.id) == :admin
    end

    test "the owner can remove an admin", %{
      conn: conn,
      owner: owner,
      admin: admin,
      project: project
    } do
      conn |> remove(owner, project.id, admin.id) |> response(204)
      assert role_of(project.id, admin.id) == nil
    end

    test "admins and owners of a sandbox's parent can't be removed from the sandbox",
         %{
           conn: conn,
           owner: owner,
           admin: admin,
           editor: editor,
           project: parent
         } do
      sandbox =
        insert(:project,
          parent: parent,
          project_users: [
            %{user: editor, role: :owner},
            %{user: admin, role: :admin},
            %{user: owner, role: :editor}
          ]
        )

      for user <- [admin, owner] do
        conn
        |> remove(editor, sandbox.id, user.id)
        |> assert_problem(422, :invalid, [
          %{
            "path" => "user_id",
            "code" => "not_allowed",
            "detail" => "can't be removed by you from this project"
          }
        ])
      end

      assert role_of(sandbox.id, admin.id) == :admin
      assert role_of(sandbox.id, owner.id) == :editor
    end

    test "a user who isn't a member is 404, and an id that isn't a UUID is 400",
         %{conn: conn, admin: admin, project: project} do
      conn
      |> remove(admin, project.id, insert(:user).id)
      |> assert_problem(404, :not_found, [])

      conn
      |> remove(admin, project.id, "not-a-uuid")
      |> assert_problem(400, :invalid_parameter)
    end
  end

  describe "who may remove" do
    test "an editor, a stranger, a superuser and a member short of MFA are refused 403 whether or not the member exists",
         %{conn: conn, editor: editor, project: project} do
      short_of_mfa = insert(:user)

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :admin}, %{user: editor}]
        )

      for {caller, project_id} <- [
            {editor, project.id},
            {insert(:user), project.id},
            {insert(:user, role: :superuser), project.id},
            {short_of_mfa, mfa_project.id}
          ],
          user_id <- [editor.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> remove(caller, project_id, user_id)
        |> assert_problem(403, :forbidden, [])
      end

      assert role_of(project.id, editor.id) == :editor
    end

    test "a project scheduled for deletion is 409 to its admin", %{conn: conn} do
      admin = insert(:user)
      editor = insert(:user)

      project =
        scheduled_project([%{user: admin, role: :admin}, %{user: editor}])

      conn
      |> remove(admin, project.id, editor.id)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
