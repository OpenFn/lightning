Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox02Test do
  @moduledoc """
  SANDBOX-02: Viewer can list a project's sandboxes.

  Route: `GET /api/projects/:project_id/sandboxes` (spec/projects.md, "List a
  project's sandboxes").
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  defp list(conn, project_id),
    do: do_get(conn, "/api/projects/#{project_id}/sandboxes")

  defp listed_ids(conn) do
    assert conn.status == 200, conn.resp_body
    body(conn)["data"] |> Enum.map(& &1["id"]) |> Enum.sort()
  end

  @tag story: "SANDBOX-02", story_line: "story"
  test "SANDBOX-02 story a viewer lists a project's sandboxes" do
    {parent, _owner} = root_project()
    viewer = member(parent, :viewer)
    sandbox = sandbox_of(parent, name: "staging")
    add_member(sandbox, viewer, :viewer)

    conn = viewer |> pat() |> list(parent.id)

    assert listed_ids(conn) == [sandbox.id]

    assert [%{"type" => "projects", "attributes" => attributes}] =
             body(conn)["data"]

    assert attributes["name"] == "staging"
  end

  @tag story: "SANDBOX-02", story_line: "req:1"
  test "SANDBOX-02 req:1 lists only sandboxes the actor collaborates on" do
    {parent, owner} = root_project()
    viewer = member(parent, :viewer)

    mine = sandbox_of(parent, name: "mine")
    add_member(mine, viewer, :viewer)

    not_mine = sandbox_of(parent, name: "not-mine")
    add_member(not_mine, owner, :owner)

    conn = viewer |> pat() |> list(parent.id)

    assert listed_ids(conn) == [mine.id]
  end

  @tag story: "SANDBOX-02", story_line: "cross:role.none"
  test "SANDBOX-02 cross:role.none a non-collaborator is refused as if the project were not there" do
    {parent, _owner} = root_project()
    outsider = insert(:user)
    sandbox = sandbox_of(parent)
    # a membership in the sandbox alone doesn't open the parent's list
    add_member(sandbox, outsider, :viewer)

    conn = outsider |> pat() |> list(parent.id)
    assert_problem!(conn, 403, "forbidden")

    missing = outsider |> pat() |> list(new_id())
    assert_problem!(missing, 403, "forbidden")
  end

  @tag story: "SANDBOX-02", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-02 cross:auth.mfa_missing a viewer without MFA on a project requiring it is refused" do
    {parent, _owner} = root_project(requires_mfa: true)
    viewer = member(parent, :viewer)
    sandbox = sandbox_of(parent)
    add_member(sandbox, viewer, :viewer)

    conn = viewer |> pat() |> list(parent.id)

    assert_problem!(conn, 403, "forbidden")
  end

  @tag story: "SANDBOX-02", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-02 cross:project.scheduled_for_deletion a project being deleted is refused" do
    {parent, _owner} = root_project()
    viewer = member(parent, :viewer)
    sandbox = sandbox_of(parent)
    add_member(sandbox, viewer, :viewer)
    schedule_deletion!(parent)

    conn = viewer |> pat() |> list(parent.id)

    assert_problem!(conn, 409, "scheduled_for_deletion")
  end

  @tag story: "SANDBOX-02", story_line: "cross:auth.missing_grant"
  test "SANDBOX-02 cross:auth.missing_grant a token without projects:write is refused" do
    {parent, _owner} = root_project()
    sandbox_of(parent)

    conn = token_without_projects_grant() |> list(parent.id)

    assert_missing_projects_grant!(conn)
  end
end
