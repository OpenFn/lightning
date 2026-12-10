defmodule LightningWeb.API.V3.Collaborators.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  defp remove(conn, user, project, membership),
    do:
      conn
      |> assign_bearer(user)
      |> delete(~p"/api/v3/projects/#{project.id}/members/#{membership.id}")

  setup do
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

    row = fn user ->
      Repo.get_by!(ProjectUser, project_id: project.id, user_id: user.id)
    end

    %{owner: owner, admin: admin, editor: editor, project: project, row: row}
  end

  test "an admin removes a collaborator, whose credentials are unlinked from the project",
       %{conn: conn, admin: admin, editor: editor, project: project, row: row} do
    credential = insert(:credential, user: editor)
    insert(:project_credential, project: project, credential: credential)
    other = insert(:project)
    insert(:project_credential, project: other, credential: credential)

    conn = remove(conn, admin, project, row.(editor))
    assert response(conn, 204) == ""

    refute Repo.get_by(ProjectUser, project_id: project.id, user_id: editor.id)

    refute Repo.get_by(ProjectCredential,
             project_id: project.id,
             credential_id: credential.id
           )

    assert Repo.get_by(ProjectCredential,
             project_id: other.id,
             credential_id: credential.id
           )
  end

  test "the owner removes an admin", %{
    conn: conn,
    owner: owner,
    admin: admin,
    project: project,
    row: row
  } do
    assert conn |> remove(owner, project, row.(admin)) |> response(204)
  end

  test "the owner can't be removed", %{
    conn: conn,
    admin: admin,
    owner: owner,
    project: project,
    row: row
  } do
    conn
    |> remove(admin, project, row.(owner))
    |> assert_problem(403, :forbidden)

    assert Repo.get_by(ProjectUser, project_id: project.id, user_id: owner.id)
  end

  test "an admin can't remove themselves", %{
    conn: conn,
    admin: admin,
    project: project,
    row: row
  } do
    conn
    |> remove(admin, project, row.(admin))
    |> assert_problem(403, :forbidden)

    assert Repo.get_by(ProjectUser, project_id: project.id, user_id: admin.id)
  end

  test "an editor is refused", %{
    conn: conn,
    editor: editor,
    admin: admin,
    project: project,
    row: row
  } do
    conn
    |> remove(editor, project, row.(admin))
    |> assert_problem(403, :forbidden)
  end

  test "a non-collaborator is refused, whether or not the membership exists",
       %{conn: conn, admin: admin, project: project, row: row} do
    stranger = insert(:user)

    conn
    |> remove(stranger, project, row.(admin))
    |> assert_problem(403, :forbidden)

    build_conn()
    |> remove(stranger, project, %{id: Ecto.UUID.generate()})
    |> assert_problem(403, :forbidden)
  end

  test "a membership that isn't in the project is not found to an admin",
       %{conn: conn, admin: admin, project: project} do
    elsewhere =
      insert(:project, project_users: [%{user: insert(:user), role: :editor}])

    [membership] = Repo.preload(elsewhere, :project_users).project_users

    conn |> remove(admin, project, membership) |> assert_problem(404, :not_found)
  end

  test "on a sandbox, admins and owners of the parent project can't be removed",
       %{
         conn: conn,
         owner: owner,
         admin: admin,
         editor: editor,
         project: project
       } do
    sandbox =
      insert(:project,
        parent: project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    sandbox_row = fn user ->
      Repo.get_by!(ProjectUser, project_id: sandbox.id, user_id: user.id)
    end

    sandbox_admin = insert(:user)
    insert(:project_user, project: sandbox, user: sandbox_admin, role: :admin)

    conn
    |> remove(sandbox_admin, sandbox, sandbox_row.(admin))
    |> assert_problem(403, :forbidden)

    assert build_conn()
           |> remove(sandbox_admin, sandbox, sandbox_row.(editor))
           |> response(204)
  end

  test "a project scheduled for deletion is refused",
       %{conn: conn, admin: admin, editor: editor, project: project, row: row} do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    conn
    |> remove(admin, project, row.(editor))
    |> assert_problem(409, :scheduled_for_deletion)
  end

  test "a member who hasn't set up MFA on a project that requires it is refused",
       %{conn: conn, admin: admin, editor: editor, project: project, row: row} do
    project |> Ecto.Changeset.change(requires_mfa: true) |> Repo.update!()

    conn
    |> remove(admin, project, row.(editor))
    |> assert_problem(403, :forbidden)
  end

  test "the service account is refused", %{
    conn: conn,
    editor: editor,
    project: project,
    row: row
  } do
    {conn, _account} = with_service_account(conn, ["projects:write"])

    conn
    |> delete(~p"/api/v3/projects/#{project.id}/members/#{row.(editor).id}")
    |> assert_problem(403, :forbidden)
  end

  test "a token without projects:write is refused", %{
    conn: conn,
    editor: editor,
    project: project,
    row: row
  } do
    {conn, _account} = with_service_account(conn, ["credentials:write"])

    conn
    |> delete(~p"/api/v3/projects/#{project.id}/members/#{row.(editor).id}")
    |> assert_problem(403, :insufficient_scope)
  end
end
