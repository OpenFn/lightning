defmodule LightningWeb.API.V3.Monitor.WorkflowHealthTest do
  @moduledoc """
  A workflow's health with a bearer token: outcomes over time and the most
  common failures, per workflow, and as a summary on the project's workflow
  list (`include=stats`).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Workflows.Snapshot

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project, name: "a")
    other = insert(:simple_workflow, project: project, name: "b")

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(viewer),
      project: project,
      workflow: workflow,
      other: other
    }
  end

  defp work_order(workflow, state, run_state, steps \\ []) do
    trigger = hd(workflow.triggers)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: insert(:dataclip),
        state: state,
        last_activity: DateTime.utc_now()
      )

    insert(:run,
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: insert(:dataclip),
      state: run_state,
      steps: steps
    )

    work_order
  end

  describe "reading a workflow's outcomes" do
    test "counts its finished work orders by state, every state present",
         %{conn: conn, project: project, workflow: workflow, other: other} do
      work_order(workflow, :success, :success)
      work_order(workflow, :success, :success)
      work_order(workflow, :failed, :failed)
      work_order(other, :crashed, :crashed)

      body =
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/outcomes?days=30"
        )
        |> json_response(200)

      assert body["counts"] == %{
               "success" => 2,
               "failed" => 1,
               "crashed" => 0,
               "cancelled" => 0,
               "killed" => 0,
               "exception" => 0,
               "lost" => 0,
               "rejected" => 0
             }

      {:ok, from, 0} = DateTime.from_iso8601(body["window"]["from"])
      {:ok, to, 0} = DateTime.from_iso8601(body["window"]["to"])
      assert DateTime.diff(to, from, :day) == 30
    end

    test "a period other than 1, 7 or 30 days is 400", %{
      conn: conn,
      project: project,
      workflow: workflow
    } do
      for days <- ["2", "abc", ""] do
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/outcomes?days=#{days}"
        )
        |> assert_problem(400, :invalid_parameter, [
          %{
            "parameter" => "days",
            "code" => "not_allowed",
            "detail" => "is invalid"
          }
        ])
      end
    end
  end

  describe "reading a workflow's failures" do
    test "groups failed work orders by where they failed, largest first",
         %{conn: conn, project: project, workflow: workflow} do
      %{jobs: [job | _]} = workflow
      {:ok, snapshot} = Snapshot.create(workflow)

      failing = fn ->
        [
          build(:step,
            job: job,
            snapshot: snapshot,
            input_dataclip: build(:dataclip),
            exit_reason: "fail",
            error_type: "RuntimeError"
          )
        ]
      end

      work_order(workflow, :failed, :failed, failing.())
      work_order(workflow, :failed, :failed, failing.())

      body =
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/failures"
        )
        |> json_response(200)

      assert body["signatures"] == [
               %{
                 "count" => 2,
                 "exit_reason" => "fail",
                 "error_type" => "RuntimeError",
                 "job_id" => job.id,
                 "step_name" => job.name,
                 "adaptor" => job.adaptor
               }
             ]
    end
  end

  describe "listing workflows with include=stats" do
    test "each workflow carries its stats, and meta the project's summary",
         %{conn: conn, project: project, workflow: workflow, other: other} do
      work_order(workflow, :success, :success)
      work_order(workflow, :failed, :failed)
      work_order(other, :success, :success)

      body =
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/workflows?include=stats&page_size=1"
        )
        |> json_response(200)

      assert [%{"id" => id, "attributes" => %{"stats" => stats}}] = body["data"]
      assert id == workflow.id

      assert %{
               "last_work_order" => %{"state" => "failed"},
               "last_failed_work_order" => %{
                 "state" => "failed",
                 "updated_at" => updated_at
               },
               "work_orders" => %{
                 "success" => 1,
                 "failed" => 1,
                 "pending" => 0,
                 "cancelled" => 0
               },
               "work_orders_count" => 2,
               "failed_work_orders_count" => 1,
               "runs" => %{"success" => 1, "failed" => 1, "pending" => 0},
               "step_count" => 0,
               "step_success_rate" => 0.0
             } = stats

      assert updated_at

      # The summary covers both workflows, though the page shows one.
      assert body["meta"]["stats"] == %{
               "work_orders" => %{
                 "total" => 3,
                 "success" => 2,
                 "failed" => 1,
                 "pending" => 0,
                 "success_rate" => 66.67,
                 "failed_percentage" => 33.33
               },
               "runs" => %{
                 "total" => 3,
                 "success" => 2,
                 "failed" => 1,
                 "pending" => 0,
                 "success_rate" => 66.67,
                 "failed_percentage" => 33.33
               }
             }

      assert body["links"]["self"] =~ "include=stats"
    end

    test "without it, no stats are computed or shown", %{
      conn: conn,
      project: project
    } do
      body =
        conn
        |> get(~p"/api/v3/projects/#{project}/workflows")
        |> json_response(200)

      refute Enum.any?(body["data"], &Map.has_key?(&1["attributes"], "stats"))
      refute Map.has_key?(body["meta"], "stats")
    end
  end
end
