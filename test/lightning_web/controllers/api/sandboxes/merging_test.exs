defmodule LightningWeb.API.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo

  setup %{conn: conn} do
    admin = insert(:user)
    viewer_on_parent = insert(:user)

    parent =
      insert(:project,
        project_users: [
          %{user_id: admin.id, role: :owner},
          %{user_id: viewer_on_parent.id, role: :viewer}
        ]
      )

    workflow = insert(:simple_workflow, project: parent, name: "intake")

    {:ok, sandbox} =
      Sandboxes.provision(parent, admin, %{name: "staging"})

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     admin: admin,
     viewer_on_parent: viewer_on_parent,
     parent: parent,
     workflow: workflow,
     sandbox: sandbox}
  end

  describe "previewing a merge" do
    test "pairs workflows by name and lists what the target would gain", %{
      conn: conn,
      admin: admin,
      parent: parent,
      sandbox: sandbox,
      workflow: workflow
    } do
      new = insert(:simple_workflow, project: sandbox, name: "reporting")

      [sandbox_intake] =
        Repo.preload(sandbox, :workflows).workflows
        |> Enum.reject(&(&1.id == new.id))

      body =
        conn
        |> assign_bearer(admin)
        |> post(
          ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merge_previews",
          %{}
        )
        |> json_response(200)

      assert %{
               "target_project_id" => parent_id,
               "workflows" => workflows,
               "credentials" => [],
               "collections" => []
             } = body["data"]

      assert parent_id == parent.id

      assert [
               %{
                 "name" => "intake",
                 "source_workflow_id" => sandbox_intake_id,
                 "target_workflow_id" => target_intake_id,
                 "diverged" => false
               },
               %{
                 "name" => "reporting",
                 "change" => "new",
                 "target_workflow_id" => nil,
                 "diverged" => false
               }
             ] = workflows

      assert sandbox_intake_id == sandbox_intake.id
      assert target_intake_id == workflow.id
    end

    test "warns when the target's workflow changed since the sandbox was made",
         %{
           conn: conn,
           admin: admin,
           parent: parent,
           sandbox: sandbox,
           workflow: workflow
         } do
      {:ok, _} =
        Lightning.WorkflowVersions.record_version(
          workflow,
          "abc123def456",
          "app"
        )

      body =
        conn
        |> assign_bearer(admin)
        |> post(
          ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merge_previews",
          %{}
        )
        |> json_response(200)

      assert [%{"name" => "intake", "diverged" => true}] =
               body["data"]["workflows"]
    end
  end

  describe "merging" do
    test "merges into the parent and schedules the sandbox for deletion", %{
      conn: conn,
      admin: admin,
      parent: parent,
      sandbox: sandbox
    } do
      insert(:simple_workflow, project: sandbox, name: "reporting")

      conn =
        conn
        |> assign_bearer(admin)
        |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{})

      body = json_response(conn, 201)

      assert body["data"]["id"] == parent.id

      assert get_resp_header(conn, "x-sandbox-scheduled-for-deletion") == [
               "true"
             ]

      assert Repo.reload!(sandbox).scheduled_deletion

      names =
        parent
        |> Repo.preload(:workflows, force: true)
        |> Map.get(:workflows)
        |> Enum.map(& &1.name)
        |> Enum.sort()

      assert names == ["intake", "reporting"]
    end

    test "brings across only the workflows chosen", %{
      conn: conn,
      admin: admin,
      parent: parent,
      sandbox: sandbox
    } do
      insert(:simple_workflow, project: sandbox, name: "reporting")
      skipped = insert(:simple_workflow, project: sandbox, name: "skipped")

      chosen =
        sandbox
        |> Repo.preload(:workflows, force: true)
        |> Map.get(:workflows)
        |> Enum.reject(&(&1.id == skipped.id))
        |> Enum.map(& &1.id)

      conn
      |> assign_bearer(admin)
      |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{
        "workflow_ids" => chosen
      })
      |> json_response(201)

      names =
        parent
        |> Repo.preload(:workflows, force: true)
        |> Map.get(:workflows)
        |> Enum.map(& &1.name)

      refute "skipped" in names
      assert "reporting" in names
    end

    test "needs editor on the target", %{
      conn: conn,
      viewer_on_parent: viewer_on_parent,
      parent: parent
    } do
      own_sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user_id: viewer_on_parent.id, role: :owner}]
        )

      conn
      |> assign_bearer(viewer_on_parent)
      |> post(~p"/api/projects/#{parent}/sandboxes/#{own_sandbox}/merges", %{})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/target_project_id",
          "code" => "no_access",
          "detail" => "needs you to be an editor or above"
        }
      ])
    end

    test "refuses a target outside the sandbox's workspace", %{
      conn: conn,
      admin: admin,
      parent: parent,
      sandbox: sandbox
    } do
      elsewhere =
        insert(:project, project_users: [%{user_id: admin.id, role: :owner}])

      conn
      |> assign_bearer(admin)
      |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{
        "target_project_id" => elsewhere.id
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/target_project_id",
          "code" => "not_allowed",
          "detail" =>
            "is the sandbox, one of its own sandboxes, outside its workspace, or scheduled for deletion"
        }
      ])
    end

    test "a caller who can't retire the sandbox is refused", %{
      conn: conn,
      viewer_on_parent: viewer_on_parent,
      parent: parent,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(viewer_on_parent)
      |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/merges", %{})
      |> assert_problem(403, :forbidden, [])
    end
  end
end
