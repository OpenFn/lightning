Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox01Test do
  @moduledoc """
  SANDBOX-01: Editor can create a sandbox from a project.

  Route: `PUT /api/projects/:project_id/sandboxes/:id` (spec/projects.md,
  "Create a sandbox").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  defp parent_with_editor(project_attrs \\ []) do
    {parent, owner} = root_project(project_attrs)
    editor = member(parent, :editor)
    %{parent: parent, owner: owner, editor: editor}
  end

  @tag story: "SANDBOX-01", story_line: "story"
  test "SANDBOX-01 story an editor creates a sandbox from a project" do
    %{parent: parent, editor: editor} = parent_with_editor()
    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "staging"})

    assert conn.status == 201, conn.resp_body
    assert %{"data" => %{"id" => ^sandbox_id, "type" => "projects"}} = body(conn)
    assert body(conn)["data"]["attributes"]["name"] == "staging"

    sandbox = Repo.get!(Project, sandbox_id)
    assert sandbox.parent_id == parent.id
    assert sandbox.name == "staging"
  end

  @tag story: "SANDBOX-01", story_line: "req:1"
  test "SANDBOX-01 req:1 copies workflows, channels, named dataclips, credential links, collaborators and settings; collections arrive empty" do
    %{parent: parent, owner: owner, editor: editor} =
      parent_with_editor(
        retention_policy: :retain_with_errors,
        history_retention_period: 30,
        dataclip_retention_period: 14
      )

    viewer = member(parent, :viewer)

    workflow_in(parent, "intake")
    workflow_in(parent, "reporting")

    Repo.insert!(%Lightning.Channels.Channel{
      name: "dhis2-proxy",
      destination_url: "https://dhis2.example.org",
      project_id: parent.id
    })

    named =
      insert(:dataclip,
        project: parent,
        name: "saved-input",
        type: :saved_input,
        body: %{"patient" => 1}
      )

    credential = insert(:credential, user: owner)
    insert(:project_credential, project: parent, credential: credential)

    collection = insert(:collection, project: parent, name: "patients")
    insert(:collection_item, collection: collection, key: "a", value: "1")

    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{
        "name" => "copy",
        "dataclip_ids" => [named.id]
      })

    assert conn.status == 201, conn.resp_body

    # workflows
    assert workflow_names(sandbox_id) == ["intake", "reporting"]

    # channels
    assert Repo.all(
             from c in Lightning.Channels.Channel,
               where: c.project_id == ^sandbox_id,
               select: c.name
           ) == ["dhis2-proxy"]

    # named dataclips
    assert Repo.all(
             from d in Lightning.Invocation.Dataclip,
               where: d.project_id == ^sandbox_id and d.name == "saved-input",
               select: d.body
           ) == [%{"patient" => 1}]

    # credential links
    assert Repo.all(
             from pc in Lightning.Projects.ProjectCredential,
               where: pc.project_id == ^sandbox_id,
               select: pc.credential_id
           ) == [credential.id]

    # collaborators: the caller owns it, the parent's owner becomes an admin,
    # everyone else keeps their role
    roles =
      Repo.all(
        from pu in Lightning.Projects.ProjectUser,
          where: pu.project_id == ^sandbox_id,
          select: {pu.user_id, pu.role}
      )
      |> Map.new()

    assert roles == %{
             editor.id => :owner,
             owner.id => :admin,
             viewer.id => :viewer
           }

    # project settings
    sandbox = Repo.get!(Project, sandbox_id)
    assert sandbox.retention_policy == :retain_with_errors
    assert sandbox.history_retention_period == 30
    assert sandbox.dataclip_retention_period == 14

    # collections arrive empty
    assert [copied] =
             Repo.all(
               from c in Lightning.Collections.Collection,
                 where: c.project_id == ^sandbox_id
             )

    assert copied.name == "patients"

    assert Repo.aggregate(
             from(i in Lightning.Collections.Item,
               where: i.collection_id == ^copied.id
             ),
             :count
           ) == 0
  end

  @tag story: "SANDBOX-01", story_line: "req:2"
  test "SANDBOX-01 req:2 triggers arrive switched off" do
    %{parent: parent, editor: editor} = parent_with_editor()
    workflow_in(parent, "intake")
    workflow_in(parent, "reporting")

    assert Repo.all(
             from t in Lightning.Workflows.Trigger,
               join: w in assoc(t, :workflow),
               where: w.project_id == ^parent.id,
               select: t.enabled
           ) == [true, true]

    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "off"})

    assert conn.status == 201, conn.resp_body

    enabled =
      Repo.all(
        from t in Lightning.Workflows.Trigger,
          join: w in assoc(t, :workflow),
          where: w.project_id == ^sandbox_id,
          select: t.enabled
      )

    assert length(enabled) == 2
    assert Enum.all?(enabled, &(&1 == false))
  end

  @tag story: "SANDBOX-01", story_line: "scen:project.sandbox"
  test "SANDBOX-01 scen:project.sandbox refused beyond the instance's nesting depth" do
    {root, _owner} = root_project()
    max_depth = Lightning.Config.max_sandbox_nesting_depth()

    # root is depth 0; build sandboxes down to depth `max_depth`
    deepest =
      Enum.reduce(1..max_depth, root, fn _, parent -> sandbox_of(parent) end)

    editor = member(deepest, :editor)
    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(deepest.id, sandbox_id, %{"name" => "too-deep"})

    assert_problem!(conn, 422, "invalid")
    refute Repo.get(Project, sandbox_id)

    # one level up is still allowed
    one_up = Repo.get!(Project, deepest.parent_id)
    editor_above = member(one_up, :editor)

    conn =
      editor_above
      |> pat()
      |> create_sandbox(one_up.id, new_id(), %{"name" => "fits"})

    assert conn.status == 201, conn.resp_body
  end

  @tag story: "SANDBOX-01", story_line: "cross:role.none"
  test "SANDBOX-01 cross:role.none a non-collaborator is refused as if the project were not there" do
    {parent, _owner} = root_project()
    outsider = insert(:user)
    sandbox_id = new_id()

    conn =
      outsider
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "nope"})

    assert_problem!(conn, 403, "forbidden")

    missing =
      outsider
      |> pat()
      |> create_sandbox(new_id(), new_id(), %{"name" => "nope"})

    assert_problem!(missing, 403, "forbidden")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-01", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-01 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused" do
    %{parent: parent, editor: editor} = parent_with_editor(requires_mfa: true)
    refute editor.mfa_enabled
    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "mfa"})

    assert_problem!(conn, 403, "forbidden")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-01", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-01 cross:project.scheduled_for_deletion a parent being deleted can't get a sandbox" do
    %{parent: parent, editor: editor} = parent_with_editor()
    schedule_deletion!(parent)
    sandbox_id = new_id()

    conn =
      editor
      |> pat()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "late"})

    assert_problem!(conn, 409, "scheduled_for_deletion")
    refute Repo.get(Project, sandbox_id)
  end

  @tag story: "SANDBOX-01", story_line: "cross:auth.missing_grant"
  test "SANDBOX-01 cross:auth.missing_grant a token without projects:write is refused" do
    {parent, _owner} = root_project()
    sandbox_id = new_id()

    conn =
      token_without_projects_grant()
      |> create_sandbox(parent.id, sandbox_id, %{"name" => "grant"})

    assert_missing_projects_grant!(conn)
    refute Repo.get(Project, sandbox_id)
  end
end
