defmodule LightningWeb.API.ProjectMembers.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers

  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    member = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: member, role: :viewer}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     member: member,
     project: project}
  end

  defp remove_membership_after_it_is_read(member) do
    after_first_query("project_users", member.id, fn user_id ->
      Repo.query!("DELETE FROM project_users WHERE user_id = $1", [user_id])
    end)
  end

  test "removing a member another request removed first is 409",
       %{conn: conn, owner: owner, member: member, project: project} do
    remove_membership_after_it_is_read(member)

    conn
    |> assign_bearer(owner)
    |> delete(~p"/api/projects/#{project}/members/#{member}")
    |> assert_problem(409, :concurrent_edit, [])

    assert role_of(project.id, member.id) == nil
  end

  test "changing the role of a member another request removed is 409",
       %{conn: conn, member: member, project: project} do
    superuser = insert(:user, role: :superuser)
    remove_membership_after_it_is_read(member)

    conn
    |> assign_bearer(superuser)
    |> put_member(project.id, member.id, %{"role" => "editor"})
    |> assert_problem(409, :concurrent_edit, [])

    assert role_of(project.id, member.id) == nil
  end
end
