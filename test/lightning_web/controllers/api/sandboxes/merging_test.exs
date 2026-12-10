defmodule LightningWeb.API.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows

  setup %{conn: conn} do
    user = insert(:user)
    token = Lightning.Accounts.generate_api_token(user)

    parent =
      insert(:project,
        name: "main",
        project_users: [%{user: user, role: :owner}]
      )

    kept = insert(:simple_workflow, project: parent, name: "kept")
    removed = insert(:simple_workflow, project: parent, name: "removed")
    Workflows.Snapshot.create(kept)
    Workflows.Snapshot.create(removed)

    {:ok, sandbox} = Sandboxes.provision(parent, user, %{name: "staging"})

    %{
      user: user,
      parent: parent,
      sandbox: sandbox,
      removed: removed,
      conn: put_req_header(conn, "authorization", "Bearer " <> token)
    }
  end

  defp sandbox_workflow(sandbox, name) do
    sandbox
    |> Repo.preload(:workflows, force: true)
    |> Map.fetch!(:workflows)
    |> Enum.find(&(&1.name == name))
  end

  defp change_in_sandbox(sandbox) do
    insert(:simple_workflow, project: sandbox, name: "added")

    sandbox
    |> sandbox_workflow("removed")
    |> Ecto.Changeset.change(
      deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()
  end

  describe "previewing a merge" do
    test "lists what the sandbox changes against its parent", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox,
      removed: removed
    } do
      change_in_sandbox(sandbox)
      added = sandbox_workflow(sandbox, "added")
      kept_source = sandbox_workflow(sandbox, "kept")

      kept_target =
        Enum.find(
          Repo.preload(parent, :workflows).workflows,
          &(&1.name == "kept")
        )

      body =
        conn
        |> post(
          ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merge_previews",
          %{}
        )
        |> json_response(200)

      assert body == %{
               "target_project_id" => parent.id,
               "workflows" => [
                 %{
                   "name" => "added",
                   "source_workflow_id" => added.id,
                   "target_workflow_id" => nil,
                   "change" => "new",
                   "diverged" => false
                 },
                 %{
                   "name" => "kept",
                   "source_workflow_id" => kept_source.id,
                   "target_workflow_id" => kept_target.id,
                   "change" => "unchanged",
                   "diverged" => false
                 },
                 %{
                   "name" => "removed",
                   "source_workflow_id" => nil,
                   "target_workflow_id" => removed.id,
                   "change" => "deleted",
                   "diverged" => false
                 }
               ],
               "credentials" => [],
               "collections" => []
             }
    end

    test "a target outside the workspace, or the sandbox itself, is 422", %{
      conn: conn,
      user: user,
      parent: parent,
      sandbox: sandbox
    } do
      outside = insert(:project, project_users: [%{user: user, role: :owner}])

      for {target, entry} <- [
            {outside.id,
             %{
               "code" => "not_allowed",
               "detail" =>
                 "is the sandbox, one of its sandboxes, or outside its workspace"
             }},
            {sandbox.id,
             %{
               "code" => "not_allowed",
               "detail" =>
                 "is the sandbox, one of its sandboxes, or outside its workspace"
             }},
            {Ecto.UUID.generate(),
             %{"code" => "not_found", "detail" => "names nothing you can see"}}
          ] do
        conn
        |> post(
          ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merge_previews",
          %{
            "target_project_id" => target
          }
        )
        |> assert_problem(422, :invalid, [
          Map.put(entry, "pointer", "#/target_project_id")
        ])
      end
    end
  end

  describe "merging" do
    test "merges the chosen workflows, then schedules the sandbox for deletion",
         %{conn: conn, parent: parent, sandbox: sandbox, removed: removed} do
      change_in_sandbox(sandbox)
      added = sandbox_workflow(sandbox, "added")

      conn =
        post(conn, ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{
          "workflow_ids" => [added.id],
          "deleted_target_workflow_ids" => [removed.id]
        })

      assert %{
               "data" => %{"id" => parent_id},
               "meta" => %{
                 "sandbox_scheduled_for_deletion" => true,
                 "diverged_workflows" => []
               }
             } = json_response(conn, 201)

      assert parent_id == parent.id

      names =
        parent
        |> Repo.preload(:workflows, force: true)
        |> Map.fetch!(:workflows)
        |> Enum.map(& &1.name)
        |> Enum.sort()

      assert names == ["added", "kept"]
      assert Projects.get_project!(sandbox.id).scheduled_deletion
    end

    test "says which workflows the target changed since the sandbox was made",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      kept =
        Enum.find(
          Repo.preload(parent, :workflows).workflows,
          &(&1.name == "kept")
        )

      Lightning.WorkflowVersions.record_version(
        kept,
        "0123456789ab",
        "app"
      )

      body =
        conn
        |> post(
          ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merge_previews",
          %{}
        )
        |> json_response(200)

      assert [%{"name" => "kept", "diverged" => true}] =
               Enum.filter(body["workflows"], & &1["diverged"])
    end

    test "a workflow id the merge can't take is 422", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      conn
      |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{
        "workflow_ids" => [Ecto.UUID.generate()]
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/workflow_ids",
          "code" => "not_found",
          "detail" => "names something this merge can't take"
        }
      ])
    end

    test "needs an editor on the target", %{
      conn: conn,
      user: user,
      sandbox: sandbox
    } do
      root = Projects.get_project!(sandbox.parent_id)

      sibling =
        insert(:project,
          parent: root,
          project_users: [%{user: user, role: :viewer}]
        )

      conn
      |> post(~p"/api/projects/#{root}/sandboxes/#{sandbox}/merges", %{
        "target_project_id" => sibling.id
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/target_project_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end

    test "an editor of the sandbox who isn't its admin is refused, for any id",
         %{conn: conn, parent: parent} do
      other = insert(:user)
      insert(:project_user, project: parent, user: other, role: :editor)
      {:ok, theirs} = Sandboxes.provision(parent, other, %{name: "theirs"})

      editor = insert(:user)
      insert(:project_user, project: parent, user: editor, role: :editor)
      insert(:project_user, project: theirs, user: editor, role: :editor)

      editor_conn =
        put_req_header(
          build_conn(),
          "authorization",
          "Bearer " <> Lightning.Accounts.generate_api_token(editor)
        )

      editor_conn
      |> post(~p"/api/projects/#{parent}/sandboxes/#{theirs}/merges", %{})
      |> assert_problem(403, :forbidden, [])

      _ = conn
    end

    test "an unknown sandbox is 404 to a member of the parent", %{
      conn: conn,
      parent: parent
    } do
      conn
      |> post(
        "/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}/merges",
        %{}
      )
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "promoting" do
    test "merges every change, removals included, into the parent", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox,
      removed: removed
    } do
      change_in_sandbox(sandbox)

      body =
        conn
        |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/promotions", %{})
        |> json_response(201)

      assert body["data"]["id"] == parent.id
      assert body["meta"]["sandbox_scheduled_for_deletion"] == true

      assert Enum.map(body["meta"]["changes"], &{&1["name"], &1["change"]}) == [
               {"added", "new"},
               {"removed", "deleted"}
             ]

      names =
        parent
        |> Repo.preload(:workflows, force: true)
        |> Map.fetch!(:workflows)
        |> Enum.map(& &1.name)
        |> Enum.sort()

      assert names == ["added", "kept"]
      assert Workflows.get_workflow(removed.id, include_deleted: true).deleted_at
    end
  end
end
