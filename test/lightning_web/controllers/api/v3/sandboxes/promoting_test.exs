defmodule LightningWeb.API.V3.Sandboxes.PromotingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers

  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    owner = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        project_users: [%{user: owner, role: :owner}]
      )

    for name <- ["Kept", "Dropped"] do
      workflow = insert(:simple_workflow, project: parent, name: name)

      {:ok, _} =
        Workflows.save_workflow(Workflows.change_workflow(workflow, %{}), owner)
    end

    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    dropped = Repo.get_by!(Workflow, project_id: sandbox.id, name: "Dropped")
    {:ok, _} = Workflows.mark_for_deletion(dropped, owner)

    kept = Repo.get_by!(Workflow, project_id: sandbox.id, name: "Kept")

    change_body(kept, "fn(s => 2)", owner)

    added = insert(:simple_workflow, project: sandbox, name: "Added")

    {:ok, _} =
      Workflows.save_workflow(Workflows.change_workflow(added, %{}), owner)

    editor = insert(:user)
    insert(:project_user, project: sandbox, user: editor, role: :editor)
    insert(:project_user, project: parent, user: editor, role: :editor)

    {:ok,
     conn:
       conn |> put_req_header("accept", "application/json") |> with_pat(editor),
     parent: parent,
     sandbox: sandbox}
  end

  describe "previewing a promotion" do
    test "an editor lists what the sandbox changes against its parent", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      conn = get(conn, ~p"/api/v3/projects/#{sandbox.id}/promotion")

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "sandbox-promotions",
                 "id" => sandbox.id,
                 "attributes" => %{
                   "workflows" => %{
                     "added" => ["Added"],
                     "removed" => ["Dropped"],
                     "changed" => ["Kept"]
                   },
                   "collections" => %{"added" => []}
                 },
                 "relationships" => %{
                   "sandbox" => %{
                     "data" => %{"type" => "projects", "id" => sandbox.id}
                   },
                   "parent" => %{
                     "data" => %{"type" => "projects", "id" => parent.id}
                   }
                 }
               }
             }
    end
  end

  describe "promoting" do
    test "an editor merges every change into the parent, removals included", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      conn = post(conn, ~p"/api/v3/projects/#{sandbox.id}/promotion")

      body = json_response(conn, 200)
      assert body["data"]["id"] == parent.id

      assert body["meta"]["promoted"]["workflows"] == %{
               "added" => ["Added"],
               "removed" => ["Dropped"],
               "changed" => ["Kept"]
             }

      names =
        Workflow
        |> Repo.all()
        |> Enum.filter(&(&1.project_id == parent.id and is_nil(&1.deleted_at)))
        |> Enum.map(& &1.name)
        |> Enum.sort()

      assert names == ["Added", "Kept"]

      assert job_bodies(parent, "Kept") == ["fn(s => 2)"]

      assert Repo.reload!(sandbox).scheduled_deletion == nil
    end

    test "a viewer of the sandbox may not promote it", %{sandbox: sandbox} do
      viewer = insert(:user)
      insert(:project_user, project: sandbox, user: viewer, role: :viewer)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(viewer)
        |> post(~p"/api/v3/projects/#{sandbox.id}/promotion")

      assert_problem(conn, 403, :forbidden, [])
    end

    test "an editor of the sandbox who is only a viewer of the parent may not promote it",
         %{sandbox: sandbox, parent: parent} do
      user = insert(:user)
      insert(:project_user, project: sandbox, user: user, role: :editor)
      insert(:project_user, project: parent, user: user, role: :viewer)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(user)
        |> post(~p"/api/v3/projects/#{sandbox.id}/promotion")

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  defp change_body(workflow, body, actor) do
    workflow = Repo.preload(workflow, [:jobs, :triggers, :edges])

    {:ok, _} =
      workflow
      |> Workflows.change_workflow(%{
        jobs: Enum.map(workflow.jobs, &%{id: &1.id, body: body})
      })
      |> Workflows.save_workflow(actor)
  end

  defp job_bodies(project, name) do
    Workflow
    |> Repo.get_by!(project_id: project.id, name: name)
    |> Repo.preload(:jobs)
    |> Map.fetch!(:jobs)
    |> Enum.map(& &1.body)
  end
end
