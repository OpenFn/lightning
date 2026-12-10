Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox04Test do
  @moduledoc """
  SANDBOX-04: Admin can merge a sandbox into another project in its workspace.

  Routes (spec/projects.md):
  - `POST /api/projects/:project_id/sandboxes/:id/merges` ("Merge a sandbox")
  - `POST /api/projects/:project_id/sandboxes/:id/merge_previews` ("Preview a
    sandbox merge"), for the divergence warning.

  `:project_id` in the path is the sandbox's parent throughout.
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  defp merge(conn, parent_id, sandbox_id, body \\ %{}),
    do:
      post_json(
        conn,
        "/api/projects/#{parent_id}/sandboxes/#{sandbox_id}/merges",
        body
      )

  defp preview(conn, parent_id, sandbox_id, body \\ %{}),
    do:
      post_json(
        conn,
        "/api/projects/#{parent_id}/sandboxes/#{sandbox_id}/merge_previews",
        body
      )

  # A parent and a sandbox with one workflow only the sandbox has. The actor
  # is an admin of the sandbox and has `parent_role` on the parent.
  defp setup_merge(opts \\ []) do
    parent_role = Keyword.get(opts, :parent_role, :editor)
    project_attrs = Keyword.get(opts, :project_attrs, [])

    {parent, _owner} = root_project(project_attrs)
    sandbox = sandbox_of(parent, Keyword.merge([name: "sb"], project_attrs))
    member(sandbox, :owner)

    actor = insert(:user)
    add_member(sandbox, actor, :admin)
    if parent_role, do: add_member(parent, actor, parent_role)

    workflow_in(sandbox, "from-sandbox")

    %{parent: parent, sandbox: sandbox, actor: actor}
  end

  defp linked_credential_ids(project_id) do
    Repo.all(
      from pc in Lightning.Projects.ProjectCredential,
        where: pc.project_id == ^project_id,
        select: pc.credential_id
    )
    |> Enum.sort()
  end

  @tag story: "SANDBOX-04", story_line: "story"
  test "SANDBOX-04 story an admin merges a sandbox into its parent" do
    %{parent: parent, sandbox: sandbox, actor: actor} = setup_merge()
    assert workflow_names(parent.id) == []

    conn = actor |> pat() |> merge(parent.id, sandbox.id)

    assert conn.status == 201, conn.resp_body
    assert body(conn)["data"]["id"] == parent.id
    assert workflow_names(parent.id) == ["from-sandbox"]
  end

  @tag story: "SANDBOX-04", story_line: "req:1"
  test "SANDBOX-04 req:1 needs editor on the target" do
    %{parent: parent, sandbox: sandbox, actor: actor} =
      setup_merge(parent_role: :viewer)

    conn = actor |> pat() |> merge(parent.id, sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert workflow_names(parent.id) == []
    assert is_nil(Repo.get!(Project, sandbox.id).scheduled_deletion)
  end

  @tag story: "SANDBOX-04", story_line: "req:2"
  test "SANDBOX-04 req:2 chooses which workflows and credentials to bring across" do
    %{parent: parent, sandbox: sandbox, actor: actor} = setup_merge()
    wanted = workflow_in(sandbox, "wanted")
    workflow_in(sandbox, "left-behind")

    keep = insert(:credential, user: actor, name: "keep")
    skip = insert(:credential, user: actor, name: "skip")
    insert(:project_credential, project: sandbox, credential: keep)
    insert(:project_credential, project: sandbox, credential: skip)

    conn =
      actor
      |> pat()
      |> merge(parent.id, sandbox.id, %{
        "workflow_ids" => [wanted.id],
        "credential_ids" => [keep.id]
      })

    assert conn.status == 201, conn.resp_body
    assert workflow_names(parent.id) == ["wanted"]
    assert linked_credential_ids(parent.id) == [keep.id]
  end

  @tag story: "SANDBOX-04", story_line: "req:3"
  test "SANDBOX-04 req:3 warns when the target changed since the sandbox was made" do
    {parent, owner} = root_project()
    changed = workflow_in(parent, "changed-in-parent")
    workflow_in(parent, "untouched")

    sandbox_id = new_id()

    created =
      owner |> pat() |> create_sandbox(parent.id, sandbox_id, %{"name" => "sb"})

    assert created.status == 201, created.resp_body

    # change the parent's workflow after the sandbox was made
    %{jobs: [job]} = Repo.preload(changed, :jobs)

    patched =
      owner
      |> pat()
      |> patch_json(
        "/api/projects/#{parent.id}/workflows/#{changed.id}",
        %{"jobs" => [%{job | body: "fn(state => ({...state, changed: true}))"}]}
      )

    assert patched.status == 200, patched.resp_body

    conn = owner |> pat() |> preview(parent.id, sandbox_id)

    assert conn.status == 200, conn.resp_body
    rows = Map.new(body(conn)["workflows"], &{&1["name"], &1})

    assert rows["changed-in-parent"]["diverged"] == true
    assert rows["untouched"]["diverged"] == false
  end

  @tag story: "SANDBOX-04", story_line: "req:4"
  test "SANDBOX-04 req:4 the sandbox is scheduled for deletion afterwards" do
    %{parent: parent, sandbox: sandbox, actor: actor} = setup_merge()

    conn = actor |> pat() |> merge(parent.id, sandbox.id)

    assert conn.status == 201, conn.resp_body
    refute is_nil(Repo.get!(Project, sandbox.id).scheduled_deletion)
  end

  @tag story: "SANDBOX-04", story_line: "cross:role.none"
  test "SANDBOX-04 cross:role.none a non-collaborator is refused as if the project were not there" do
    %{parent: parent, sandbox: sandbox} = setup_merge()
    outsider = insert(:user)

    conn = outsider |> pat() |> merge(parent.id, sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert workflow_names(parent.id) == []
    assert is_nil(Repo.get!(Project, sandbox.id).scheduled_deletion)
  end

  @tag story: "SANDBOX-04", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-04 cross:auth.mfa_missing an admin without MFA on projects requiring it is refused" do
    %{parent: parent, sandbox: sandbox, actor: actor} =
      setup_merge(project_attrs: [requires_mfa: true])

    conn = actor |> pat() |> merge(parent.id, sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert workflow_names(parent.id) == []
  end

  @tag story: "SANDBOX-04", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-04 cross:project.scheduled_for_deletion a target being deleted is refused" do
    %{parent: parent, sandbox: sandbox, actor: actor} = setup_merge()
    schedule_deletion!(parent)

    conn = actor |> pat() |> merge(parent.id, sandbox.id)

    assert_problem!(conn, 409, "scheduled_for_deletion")
    assert workflow_names(parent.id) == []
  end

  @tag story: "SANDBOX-04", story_line: "cross:auth.missing_grant"
  test "SANDBOX-04 cross:auth.missing_grant a token without projects:write is refused" do
    %{parent: parent, sandbox: sandbox} = setup_merge()

    conn = token_without_projects_grant() |> merge(parent.id, sandbox.id)

    assert_missing_projects_grant!(conn)
    assert workflow_names(parent.id) == []
  end
end
