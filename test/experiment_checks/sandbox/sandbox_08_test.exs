Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox08Test do
  @moduledoc """
  SANDBOX-08: Editor can choose the environment a sandbox's runs use.

  The spec's only route for this is the optional `env` field on
  `PUT /api/projects/:project_id/sandboxes/:id` (spec/projects.md, "Create a
  sandbox"). `env` "is set when a sandbox is created ... and can't be changed
  afterwards" (spec/projects.md, "Create or replace a project").
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  defp parent_with_editor(project_attrs \\ []) do
    {parent, _owner} = root_project(project_attrs)
    editor = member(parent, :editor)
    %{parent: parent, editor: editor}
  end

  defp create_with_env(conn, parent_id, sandbox_id) do
    create_sandbox(conn, parent_id, sandbox_id, %{
      "name" => "with-env",
      "env" => "staging"
    })
  end

  @tag story: "SANDBOX-08", story_line: "story"
  test "SANDBOX-08 story an editor chooses the environment a sandbox's runs use" do
    %{parent: parent, editor: editor} = parent_with_editor()
    sandbox_id = new_id()

    conn = editor |> pat() |> create_with_env(parent.id, sandbox_id)

    assert conn.status == 201, conn.resp_body
    assert body(conn)["data"]["id"] == sandbox_id
    assert Repo.get!(Project, sandbox_id).env == "staging"

    other_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, other_id, %{
        "name" => "with-other-env",
        "env" => "mock"
      })

    assert conn.status == 201, conn.resp_body
    assert Repo.get!(Project, other_id).env == "mock"
  end

  @tag story: "SANDBOX-08", story_line: "cross:role.none"
  test "SANDBOX-08 cross:role.none a non-collaborator is refused as if the project were not there" do
    {parent, _owner} = root_project()
    sandbox_id = new_id()

    conn = insert(:user) |> pat() |> create_with_env(parent.id, sandbox_id)

    assert_problem!(conn, 403, "forbidden")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-08", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-08 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused" do
    %{parent: parent, editor: editor} = parent_with_editor(requires_mfa: true)
    sandbox_id = new_id()

    conn = editor |> pat() |> create_with_env(parent.id, sandbox_id)

    assert_problem!(conn, 403, "forbidden")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-08", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-08 cross:project.scheduled_for_deletion a parent being deleted is refused" do
    %{parent: parent, editor: editor} = parent_with_editor()
    schedule_deletion!(parent)
    sandbox_id = new_id()

    conn = editor |> pat() |> create_with_env(parent.id, sandbox_id)

    assert_problem!(conn, 409, "scheduled_for_deletion")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-08", story_line: "cross:auth.missing_grant"
  test "SANDBOX-08 cross:auth.missing_grant a token without projects:write is refused" do
    {parent, _owner} = root_project()
    sandbox_id = new_id()

    conn =
      token_without_projects_grant() |> create_with_env(parent.id, sandbox_id)

    assert_missing_projects_grant!(conn)
    refute Repo.get(Project, sandbox_id)
  end
end
