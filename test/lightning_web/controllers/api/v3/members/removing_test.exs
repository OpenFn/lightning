defmodule LightningWeb.API.V3.Members.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp remove(conn, project_id, id),
    do: delete(conn, ~p"/api/v3/projects/#{project_id}/members/#{id}")

  defp project_with(roles) do
    users = Enum.map(roles, fn _ -> insert(:user) end)

    project =
      insert(:project,
        project_users: Enum.zip_with(users, roles, &%{user_id: &1.id, role: &2})
      )

    {project, users}
  end

  defp membership(project, user),
    do: Repo.get_by!(ProjectUser, project_id: project.id, user_id: user.id)

  describe "removing" do
    test "an admin removes an editor, unlinking the editor's credentials and auditing it",
         %{conn: conn} do
      {project, [_owner, admin, editor]} =
        project_with([:owner, :admin, :editor])

      credential = insert(:credential, user: editor)
      insert(:project_credential, project: project, credential: credential)
      editor_row = membership(project, editor)

      conn = conn |> with_pat(admin) |> remove(project.id, editor_row.id)

      assert response(conn, 204) == ""
      refute Repo.get(ProjectUser, editor_row.id)

      refute Repo.get_by(ProjectCredential,
               project_id: project.id,
               credential_id: credential.id
             )

      assert Repo.get_by(Lightning.Auditing.Audit,
               item_id: project.id,
               event: "collaborator_removed",
               actor_id: admin.id
             )
    end

    test "the service account removes a collaborator", %{conn: conn} do
      {project, [_owner, viewer]} = project_with([:owner, :viewer])
      {conn, _account} = with_service_account(conn, ["projects:write"])
      viewer_row = membership(project, viewer)

      conn = remove(conn, project.id, viewer_row.id)

      assert response(conn, 204) == ""
      refute Repo.get(ProjectUser, viewer_row.id)
    end
  end

  describe "refusals" do
    test "the owner, and an admin removing themselves, are protected",
         %{conn: conn} do
      {project, [owner, admin]} = project_with([:owner, :admin])

      for target <- [owner, admin] do
        row = membership(project, target)
        conn = conn |> with_pat(admin) |> remove(project.id, row.id)

        assert_problem(conn, 409, :member_protected, [])
        assert Repo.get(ProjectUser, row.id)
      end
    end

    test "in a sandbox, an admin of the parent project is protected",
         %{conn: conn} do
      {parent, [owner, parent_admin]} = project_with([:owner, :admin])

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [
            %{user_id: owner.id, role: :owner},
            %{user_id: parent_admin.id, role: :editor}
          ]
        )

      row = membership(sandbox, parent_admin)
      conn = conn |> with_pat(owner) |> remove(sandbox.id, row.id)

      assert_problem(conn, 409, :member_protected, [])
      assert Repo.get(ProjectUser, row.id)
    end
  end

  describe "who may reach it" do
    test "a non-member, a viewer and an editor get 403 for an existing, unknown or malformed id",
         %{conn: conn} do
      {project, [_owner, viewer, editor, other]} =
        project_with([:owner, :viewer, :editor, :viewer])

      outsider = insert(:user)
      other_row = membership(project, other)

      for caller <- [outsider, viewer, editor],
          id <- [other_row.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(caller) |> remove(project.id, id)
        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.get(ProjectUser, other_row.id)
    end

    test "an admin gets 404 for an unknown id or one in another project, and 400 for a malformed one",
         %{conn: conn} do
      {project, [_owner, admin]} = project_with([:owner, :admin])
      {other_project, [other_owner]} = project_with([:owner])

      for id <- [Ecto.UUID.generate(), membership(other_project, other_owner).id] do
        conn = conn |> with_pat(admin) |> remove(project.id, id)
        assert_problem(conn, 404, :not_found, [])
      end

      conn = conn |> with_pat(admin) |> remove(project.id, "not-a-uuid")

      assert_problem(conn, 400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end

    test "a project scheduled for deletion is refused", %{conn: conn} do
      {project, [_owner, admin, editor]} =
        project_with([:owner, :admin, :editor])

      project
      |> Ecto.Changeset.change(scheduled_deletion: DateTime.utc_now(:second))
      |> Repo.update!()

      row = membership(project, editor)
      conn = conn |> with_pat(admin) |> remove(project.id, row.id)

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
