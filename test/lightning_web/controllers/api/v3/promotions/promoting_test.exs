defmodule LightningWeb.API.V3.Promotions.PromotingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowRelease

  setup %{conn: conn} do
    owner = insert(:user)
    editor = insert(:user)

    parent =
      insert(:project,
        project_users: [
          %{user_id: owner.id, role: :owner},
          %{user_id: editor.id, role: :editor}
        ]
      )

    kept = insert(:simple_workflow, project: parent, name: "kept")
    to_remove = insert(:simple_workflow, project: parent, name: "to-remove")
    to_change = insert(:simple_workflow, project: parent, name: "to-change")

    for workflow <- [kept, to_remove, to_change],
        do: Lightning.WorkflowVersions.ensure_version_recorded(workflow)

    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     editor: editor,
     parent: parent,
     sandbox: sandbox}
  end

  defp promote(conn, sandbox_id, body \\ %{}) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v3/projects/#{sandbox_id}/promotions", Jason.encode!(body))
  end

  defp live_workflow(project_id, name),
    do:
      Repo.one(
        from w in Workflow,
          where:
            w.project_id == ^project_id and w.name == ^name and
              is_nil(w.deleted_at)
      )

  # Changes in the sandbox: one workflow added, one changed, one removed.
  defp change_sandbox(sandbox) do
    insert(:simple_workflow, project: sandbox, name: "added")

    changed = live_workflow(sandbox.id, "to-change")

    {:ok, _} =
      Lightning.WorkflowVersions.record_version(changed, "fffeeeddd111", "app")

    removed = live_workflow(sandbox.id, "to-remove")
    {:ok, _} = Lightning.Workflows.mark_for_deletion(removed, insert(:user))
  end

  describe "listing what a sandbox changes" do
    test "a dry run lists added, changed and removed workflows and merges nothing",
         %{conn: conn, editor: editor, parent: parent, sandbox: sandbox} do
      change_sandbox(sandbox)

      conn =
        conn
        |> with_pat(editor)
        |> promote(sandbox.id, %{
          "data" => %{"type" => "promotions"},
          "meta" => %{"dry_run" => true}
        })

      assert %{
               "data" => %{
                 "type" => "promotions",
                 "attributes" => %{"dry_run" => true, "changes" => changes},
                 "relationships" => %{
                   "source" => %{"data" => %{"id" => source_id}},
                   "target" => %{"data" => %{"id" => target_id}}
                 }
               }
             } = json_response(conn, 200)

      assert {source_id, target_id} == {sandbox.id, parent.id}

      assert Enum.map(changes, &{&1["name"], &1["change"]}) == [
               {"added", "added"},
               {"to-change", "changed"},
               {"to-remove", "removed"}
             ]

      refute live_workflow(parent.id, "added")
      assert live_workflow(parent.id, "to-remove")
    end
  end

  describe "promoting" do
    test "merges the changes into the parent, removals included, as a new promoted version; the sandbox stays",
         %{conn: conn, editor: editor, parent: parent, sandbox: sandbox} do
      change_sandbox(sandbox)

      conn = conn |> with_pat(editor) |> promote(sandbox.id)

      assert %{
               "data" => %{
                 "attributes" => %{"dry_run" => false, "changes" => changes}
               }
             } =
               json_response(conn, 201)

      assert length(changes) == 3

      added = live_workflow(parent.id, "added")
      assert added
      refute live_workflow(parent.id, "to-remove")
      assert live_workflow(parent.id, "kept")

      assert Repo.exists?(
               from r in WorkflowRelease,
                 where:
                   r.workflow_id == ^added.id and r.kind == :promote and
                     r.source_project_id == ^sandbox.id
             )

      refute Repo.reload!(sandbox).scheduled_deletion
    end

    test "a sandbox with no changes is 409 no_changes", %{
      conn: conn,
      owner: owner,
      sandbox: sandbox
    } do
      conn = conn |> with_pat(owner) |> promote(sandbox.id)
      assert_problem(conn, 409, :no_changes, [])
    end

    test "a project in main is 409 not_a_sandbox", %{
      conn: conn,
      owner: owner,
      parent: parent
    } do
      conn = conn |> with_pat(owner) |> promote(parent.id)
      assert_problem(conn, 409, :not_a_sandbox, [])
    end
  end

  describe "who may reach it" do
    test "a viewer of the sandbox, a non-member, and the service account get 403",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      viewer = insert(:user)
      insert(:project_user, project: sandbox, user: viewer, role: :viewer)
      {sa_conn, _account} = with_service_account(conn, ["projects:write"])

      callers = [with_pat(conn, viewer), with_pat(conn, insert(:user)), sa_conn]

      for caller <- callers,
          id <- [sandbox.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller |> promote(id) |> assert_problem(403, :forbidden, [])
      end

      assert live_workflow(parent.id, "to-remove")
    end

    test "an editor of the sandbox who isn't an editor of the parent gets 403",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      sandbox_only = insert(:user)
      insert(:project_user, project: sandbox, user: sandbox_only, role: :editor)
      insert(:project_user, project: parent, user: sandbox_only, role: :viewer)
      change_sandbox(sandbox)

      conn = conn |> with_pat(sandbox_only) |> promote(sandbox.id)
      assert_problem(conn, 403, :forbidden, [])
      refute live_workflow(parent.id, "added")
    end
  end
end
