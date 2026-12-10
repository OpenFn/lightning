defmodule LightningWeb.API.V3.Memberships.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp remove(conn, project, id),
    do: delete(conn, ~p"/api/v3/projects/#{project.id}/memberships/#{id}")

  describe "removing a collaborator" do
    test "an admin removes an editor, whose credentials are unlinked from the project",
         %{conn: conn} do
      [admin, editor] = insert_list(2, :user)

      project =
        insert(:project,
          project_users: [
            %{user: insert(:user), role: :owner},
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      credential = insert(:credential, user: editor)
      insert(:project_credential, project: project, credential: credential)

      membership =
        Repo.get_by!(ProjectUser, project_id: project.id, user_id: editor.id)

      conn = conn |> with_pat(admin) |> remove(project, membership.id)

      assert response(conn, 204) == ""
      refute Repo.get(ProjectUser, membership.id)

      refute Repo.get_by(ProjectCredential,
               project_id: project.id,
               credential_id: credential.id
             )
    end
  end

  describe "refusals" do
    test "the owner, an admin themselves, and a parent admin in a sandbox can't be removed",
         %{conn: conn} do
      [owner, admin, parent_admin] = insert_list(3, :user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin},
            %{user: parent_admin, role: :admin}
          ]
        )

      sandbox =
        insert(:project,
          parent: project,
          project_users: [
            %{user: admin, role: :owner},
            %{user: parent_admin, role: :editor}
          ]
        )

      row = &Repo.get_by!(ProjectUser, project_id: &1.id, user_id: &2.id)

      for {caller, in_project, member} <- [
            {admin, project, owner},
            {admin, project, admin},
            {admin, sandbox, parent_admin}
          ] do
        membership = row.(in_project, member)
        conn = conn |> with_pat(caller) |> remove(in_project, membership.id)

        assert_problem(conn, 403, :forbidden, [])
        assert Repo.get(ProjectUser, membership.id)
      end
    end

    test "the service account may not remove a collaborator", %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      editor = insert(:user)

      membership =
        insert(:project_user, project: project, user: editor, role: :editor)

      {conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(conn, [
          "projects:write"
        ])

      conn = remove(conn, project, membership.id)

      assert_problem(conn, 403, :forbidden, [])
      assert Repo.get(ProjectUser, membership.id)
    end
  end

  describe "who may reach it" do
    test "an editor gets the same 403 for a real, unknown and malformed membership; an admin gets 404 and 400",
         %{conn: conn} do
      [admin, editor] = insert_list(2, :user)

      project =
        insert(:project,
          project_users: [
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      membership =
        Repo.get_by!(ProjectUser, project_id: project.id, user_id: admin.id)

      unknown = Ecto.UUID.generate()

      for id <- [membership.id, unknown, "not-a-uuid"] do
        conn = conn |> with_pat(editor) |> remove(project, id)
        assert_problem(conn, 403, :forbidden, [])
      end

      admin_conn = with_pat(conn, admin)
      assert_problem(remove(admin_conn, project, unknown), 404, :not_found, [])

      conn = remove(admin_conn, project, "not-a-uuid")

      assert_problem(conn, 400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "a project scheduled for deletion is 409", %{conn: conn} do
      admin = insert(:user)
      project = scheduled_project([%{user: admin, role: :admin}])

      conn = conn |> with_pat(admin) |> remove(project, Ecto.UUID.generate())
      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
