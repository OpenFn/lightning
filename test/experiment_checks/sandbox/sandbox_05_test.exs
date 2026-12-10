Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox05Test do
  @moduledoc """
  SANDBOX-05: Admin can delete a sandbox.

  Route: `DELETE /api/projects/:id` with the sandbox's id (spec/projects.md,
  "Delete a project"). Deleting schedules the project for deletion.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  defp delete_project(conn, id), do: do_delete(conn, "/api/projects/#{id}")

  defp scheduled?(id) do
    case Repo.get(Project, id) do
      # removed outright also counts as gone
      nil -> true
      project -> not is_nil(project.scheduled_deletion)
    end
  end

  defp sandbox_with_admin(sandbox_attrs \\ []) do
    {parent, _owner} = root_project()
    sandbox = sandbox_of(parent, sandbox_attrs)
    member(sandbox, :owner)
    admin = member(sandbox, :admin)
    %{parent: parent, sandbox: sandbox, admin: admin}
  end

  @tag story: "SANDBOX-05", story_line: "story"
  test "SANDBOX-05 story an admin deletes a sandbox" do
    %{parent: parent, sandbox: sandbox, admin: admin} = sandbox_with_admin()

    conn = admin |> pat() |> delete_project(sandbox.id)

    assert conn.status == 204, conn.resp_body
    assert conn.resp_body == ""
    assert scheduled?(sandbox.id)
    assert is_nil(Repo.get!(Project, parent.id).scheduled_deletion)
  end

  @tag story: "SANDBOX-05", story_line: "req:1"
  test "SANDBOX-05 req:1 its own sandboxes go too" do
    %{parent: parent, sandbox: sandbox, admin: admin} = sandbox_with_admin()
    child = sandbox_of(sandbox)
    grandchild = sandbox_of(child)
    sibling = sandbox_of(parent)

    conn = admin |> pat() |> delete_project(sandbox.id)

    assert conn.status == 204, conn.resp_body
    assert scheduled?(sandbox.id)
    assert scheduled?(child.id)
    assert scheduled?(grandchild.id)
    refute scheduled?(sibling.id)
  end

  @tag story: "SANDBOX-05", story_line: "req:2"
  test "SANDBOX-05 req:2 root project admins can delete any sandbox in the workspace" do
    {root, _owner} = root_project()
    root_admin = member(root, :admin)
    middle = sandbox_of(root)
    member(middle, :owner)
    deep = sandbox_of(middle)
    member(deep, :owner)

    conn = root_admin |> pat() |> delete_project(deep.id)

    assert conn.status == 204, conn.resp_body
    assert scheduled?(deep.id)
    refute scheduled?(middle.id)
  end

  @tag story: "SANDBOX-05", story_line: "cross:role.none"
  test "SANDBOX-05 cross:role.none a non-collaborator is refused as if the sandbox were not there" do
    %{sandbox: sandbox} = sandbox_with_admin()

    conn = insert(:user) |> pat() |> delete_project(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    refute scheduled?(sandbox.id)
  end

  @tag story: "SANDBOX-05", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-05 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused" do
    %{sandbox: sandbox, admin: admin} = sandbox_with_admin(requires_mfa: true)

    conn = admin |> pat() |> delete_project(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    refute scheduled?(sandbox.id)
  end

  @tag story: "SANDBOX-05", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-05 cross:project.scheduled_for_deletion deleting a sandbox already being deleted is refused" do
    %{sandbox: sandbox, admin: admin} = sandbox_with_admin()
    schedule_deletion!(sandbox)

    conn = admin |> pat() |> delete_project(sandbox.id)

    assert_problem!(conn, 409, "scheduled_for_deletion")
  end

  @tag story: "SANDBOX-05", story_line: "cross:auth.missing_grant"
  test "SANDBOX-05 cross:auth.missing_grant a token without projects:write is refused" do
    %{sandbox: sandbox} = sandbox_with_admin()

    conn = token_without_projects_grant() |> delete_project(sandbox.id)

    assert_missing_projects_grant!(conn)
    refute scheduled?(sandbox.id)
  end
end
