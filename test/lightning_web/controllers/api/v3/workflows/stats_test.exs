defmodule LightningWeb.API.V3.Workflows.StatsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    project = insert(:project, project_users: [%{user: user, role: :viewer}])
    busy = insert(:simple_workflow, project: project, name: "a busy")
    quiet = insert(:simple_workflow, project: project, name: "b quiet")
    %{project: project, busy: busy, quiet: quiet}
  end

  defp work_order(workflow, state) do
    insert(:workorder,
      workflow: workflow,
      trigger: hd(workflow.triggers),
      dataclip: insert(:dataclip),
      state: state,
      last_activity: DateTime.utc_now()
    )
  end

  defp list(conn, project, query) do
    conn
    |> get(~p"/api/v3/projects/#{project}/workflows?#{query}")
    |> json_response(200)
  end

  describe "reading the workflow list with stats" do
    test "puts each workflow's last-30-day figures in its meta, and the project's totals across every workflow in the document's meta",
         %{conn: conn, project: project, busy: busy} do
      work_order(busy, :success)
      failed = work_order(busy, :failed)

      insert(:run,
        work_order: failed,
        starting_trigger: failed.trigger,
        dataclip: insert(:dataclip),
        state: :failed
      )

      # Another project's work is not counted.
      work_order(insert(:simple_workflow), :failed)

      # Page size one, so only `busy` is on the page, while the project's totals
      # still cover both workflows.
      body = list(conn, project, include: "stats", page_size: 1)

      assert [%{"id" => id, "meta" => %{"stats" => stats}}] = body["data"]
      assert id == busy.id

      assert %{
               "work_orders" => %{
                 "success" => 1,
                 "failed" => 1,
                 "pending" => 0,
                 "cancelled" => 0
               },
               "work_orders_count" => 2,
               "failed_work_orders_count" => 1,
               "runs" => %{"success" => 0, "failed" => 1, "pending" => 0},
               "step_count" => 0,
               "step_success_rate" => 0.0,
               "last_work_order" => %{"state" => last_state},
               "last_failed_work_order" => %{"state" => "failed"}
             } = stats

      assert last_state in ["success", "failed"]

      assert body["meta"]["stats"] == %{
               "work_orders" => %{
                 "total" => 2,
                 "success" => 1,
                 "failed" => 1,
                 "pending" => 0,
                 "failed_percentage" => 50.0,
                 "success_rate" => 50.0
               },
               "runs" => %{
                 "total" => 1,
                 "success" => 0,
                 "failed" => 1,
                 "pending" => 0,
                 "failed_percentage" => 100.0,
                 "success_rate" => 0.0
               }
             }

      assert body["meta"]["total_entries"] == 2
      assert body["links"]["self"] =~ "include=stats"
      assert body["included"] == []
    end

    test "a workflow with no work leads zeroes, and without include there are no stats",
         %{conn: conn, project: project, quiet: quiet} do
      body = list(conn, project, include: "stats")

      quiet_stats =
        Enum.find_value(body["data"], fn
          %{"id" => id, "meta" => %{"stats" => stats}} when id == quiet.id ->
            stats

          _ ->
            nil
        end)

      assert quiet_stats["work_orders_count"] == 0

      assert quiet_stats["last_work_order"] == %{
               "state" => nil,
               "updated_at" => nil
             }

      plain = list(conn, project, [])
      refute Enum.any?(plain["data"], &Map.has_key?(&1, "meta"))
      refute Map.has_key?(plain["meta"], "stats")
    end
  end
end
