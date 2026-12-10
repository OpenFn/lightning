defmodule LightningWeb.API.ProjectMembers.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.ApiMembersHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    owner = insert(:user)
    editor = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: editor, role: :editor}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     editor: editor,
     project: project}
  end

  defp remove_membership_once_read(project, user) do
    after_first_query("project_users", user.id, fn _id ->
      Lightning.Repo.query!(
        "DELETE FROM project_users WHERE project_id = $1 AND user_id = $2",
        [Ecto.UUID.dump!(project.id), Ecto.UUID.dump!(user.id)]
      )
    end)
  end

  describe "stale writes" do
    test "a role change whose member another request removed mid-write is 409 concurrent_edit",
         %{conn: conn, editor: editor, project: project} do
      remove_membership_once_read(project, editor)

      conn
      |> with_pat(insert(:user, role: :superuser))
      |> put_member(project.id, editor.id, %{"role" => "viewer"})
      |> assert_problem(409, :concurrent_edit, [])

      assert role_of(project.id, editor.id) == nil
    end

    test "a removal whose member another request removed mid-write is 409 concurrent_edit",
         %{conn: conn, owner: owner, editor: editor, project: project} do
      remove_membership_once_read(project, editor)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/members/#{editor.id}")
      |> assert_problem(409, :concurrent_edit, [])

      assert role_of(project.id, editor.id) == nil
    end
  end
end
