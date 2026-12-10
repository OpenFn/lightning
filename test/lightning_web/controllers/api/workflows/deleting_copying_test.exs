defmodule LightningWeb.API.Workflows.DeletingCopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  describe "deleting" do
    test "an editor marks the workflow deleted, its triggers off, its history kept",
         %{conn: conn, project: project} do
      workflow =
        insert(:simple_workflow, project: project) |> Repo.preload(:triggers)

      work_order = insert(:workorder, workflow: workflow)

      conn =
        delete(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}")

      assert response(conn, 204) == ""

      deleted = Repo.get!(Workflow, workflow.id) |> Repo.preload(:triggers)
      assert %DateTime{} = deleted.deleted_at
      assert Enum.all?(deleted.triggers, &(&1.enabled == false))
      assert Repo.get!(Lightning.WorkOrder, work_order.id)

      conn =
        get(
          recycle(conn),
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}"
        )

      assert_problem(conn, 404, :not_found, [])
    end

    @tag role: :viewer
    test "a viewer is refused", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn =
        delete(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}")

      assert_problem(conn, 403, :forbidden, [])
      assert is_nil(Repo.get!(Workflow, workflow.id).deleted_at)
    end
  end

  describe "copying" do
    test "copies jobs, triggers and edges under new ids, every trigger off",
         %{conn: conn, project: project} do
      workflow =
        insert(:simple_workflow, project: project, name: "orig")
        |> Repo.preload([:jobs, :triggers, :edges])

      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          Jason.encode!(%{})
        )

      assert %{"workflow" => copy} = json_response(conn, 201)
      assert copy["name"] == "orig (copy)"
      assert copy["id"] != workflow.id
      assert [job] = copy["jobs"]
      assert job["id"] != hd(workflow.jobs).id
      assert job["body"] == hd(workflow.jobs).body
      assert [trigger] = copy["triggers"]
      assert trigger["enabled"] == false
      assert [edge] = copy["edges"]
      assert edge["source_trigger_id"] == trigger["id"]
      assert edge["target_job_id"] == job["id"]
    end

    test "takes a name", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          Jason.encode!(%{name: "Copied"})
        )

      assert %{"workflow" => %{"name" => "Copied"}} = json_response(conn, 201)
    end

    @tag role: :viewer
    test "a viewer is refused", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          Jason.encode!(%{})
        )

      assert_problem(conn, 403, :forbidden, [])
    end
  end
end
