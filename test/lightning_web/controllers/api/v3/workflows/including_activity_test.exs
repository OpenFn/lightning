defmodule LightningWeb.API.V3.Workflows.IncludingActivityTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  alias Lightning.DashboardStats

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    project = insert(:project, project_users: [%{user: user, role: :viewer}])
    busy = insert(:simple_workflow, project: project, name: "a busy")

    %{
      project: project,
      busy: busy,
      idle: insert(:simple_workflow, project: project, name: "b idle"),
      dataclip: insert(:dataclip, project: project)
    }
  end

  describe "listing with stats, last_run and last_work_order" do
    test "puts each workflow's counts, newest run and latest work order in included",
         context do
      %{busy: busy, idle: idle} = context

      work_order =
        work_order(context, busy, :failed, ago(2, :hour),
          inserted_at: ago(3, :hour)
        )

      run =
        run(context, work_order, :failed, ago(2, :hour),
          started_at: ago(2, :hour),
          finished_at: ago(1, :hour),
          error_type: "RuntimeError"
        )

      before = DateTime.utc_now()
      response = list(context, "stats,last_run,last_work_order")
      since = since(response, before)

      assert response["data"] |> Enum.map(& &1["relationships"]) == [
               %{
                 "project" => to_one("projects", context.project),
                 "stats" => to_one("workflow-stats", busy),
                 "last_run" => to_one("runs", run),
                 "last_work_order" => to_one("work-orders", work_order)
               },
               %{
                 "project" => to_one("projects", context.project),
                 "stats" => to_one("workflow-stats", idle),
                 "last_run" => %{"data" => nil},
                 "last_work_order" => %{"data" => nil}
               }
             ]

      assert response["included"] == [
               %{
                 "type" => "workflow-stats",
                 "id" => busy.id,
                 "attributes" => %{
                   "work_orders_count" => 1,
                   "failed_work_orders_count" => 1,
                   "since" => since
                 }
               },
               %{
                 "type" => "runs",
                 "id" => run.id,
                 "attributes" => %{
                   "state" => "failed",
                   "started_at" => iso(run.started_at),
                   "finished_at" => iso(run.finished_at),
                   "priority" => "normal",
                   "error_type" => "RuntimeError",
                   "inserted_at" => iso(run.inserted_at)
                 }
               },
               %{
                 "type" => "work-orders",
                 "id" => work_order.id,
                 "attributes" => %{
                   "state" => "failed",
                   "inserted_at" => iso(work_order.inserted_at),
                   "last_activity" => iso(work_order.last_activity)
                 }
               },
               %{
                 "type" => "workflow-stats",
                 "id" => idle.id,
                 "attributes" => %{
                   "work_orders_count" => 0,
                   "failed_work_orders_count" => 0,
                   "since" => since
                 }
               }
             ]

      assert response["links"]["self"] =~
               "include=stats%2Clast_run%2Clast_work_order"
    end

    test "each comes alone, and none comes unless asked for", context do
      run(context, work_order(context, context.busy, :success, ago(1, :hour)))

      for {include, names, types} <- [
            {nil, ["project"], []},
            {"triggers", ["project", "triggers"], ["triggers", "triggers"]},
            {"stats", ["project", "stats"],
             ["workflow-stats", "workflow-stats"]},
            {"last_run", ["last_run", "project"], ["runs"]},
            {"last_work_order", ["last_work_order", "project"], ["work-orders"]}
          ] do
        response = list(context, include)

        for record <- response["data"] do
          assert Map.keys(record["relationships"]) == names, "include=#{include}"
        end

        assert Enum.map(response["included"], & &1["type"]) == types,
               "include=#{include}"
      end
    end

    test "counts only work orders active in the last 30 days, every state, failed by outcome, as the workflow dashboard does",
         context do
      %{busy: busy} = context
      failure_states = Lightning.WorkOrder.failure_states()

      for state <- failure_states,
          do: work_order(context, busy, state, ago(1, :day))

      for state <- [:success, :cancelled, :pending, :running],
          do: work_order(context, busy, state, ago(1, :day))

      # Made long ago but active since, so it counts.
      work_order(context, busy, :success, ago(1, :day),
        inserted_at: ago(40, :day)
      )

      old = work_order(context, busy, :failed, ago(31, :day))

      stats = included(list(context, "stats,last_work_order"))

      assert stats[{"workflow-stats", busy.id}]["attributes"]
             |> Map.delete("since") == %{
               "work_orders_count" => length(failure_states) + 5,
               "failed_work_orders_count" => length(failure_states)
             }

      [dashboard] = DashboardStats.get_workflows_stats([busy])

      assert {dashboard.workorders_count, dashboard.failed_workorders_count} ==
               {length(failure_states) + 5, length(failure_states)}

      refute Map.has_key?(stats, {"work-orders", old.id})
    end

    test "picks the newest run and latest work order ever, a retry and records older than 30 days included",
         context do
      %{busy: busy, idle: idle} = context

      old_work_order = work_order(context, idle, :success, ago(60, :day))
      old_run = run(context, old_work_order, :success, ago(60, :day))

      first = work_order(context, busy, :failed, ago(3, :day))
      run(context, first, :failed, ago(5, :day))

      # A retry: a new run on the older work order, which brings its activity
      # forward.
      retried = work_order(context, busy, :success, ago(1, :hour))
      run(context, retried, :failed, ago(4, :day))
      retry = run(context, retried, :success, ago(2, :hour))

      later = work_order(context, busy, :pending, ago(2, :hour))
      run(context, later, :available, ago(3, :hour))

      # Another project's newer records never show.
      other = insert(:simple_workflow)
      other_context = %{context | dataclip: insert(:dataclip)}
      run(context, work_order(other_context, other, :success, ago(1, :minute)))

      response = list(context, "last_run,last_work_order")

      assert response["data"]
             |> Enum.map(&Map.delete(&1["relationships"], "project")) ==
               [
                 %{
                   "last_run" => to_one("runs", retry),
                   "last_work_order" => to_one("work-orders", retried)
                 },
                 %{
                   "last_run" => to_one("runs", old_run),
                   "last_work_order" => to_one("work-orders", old_work_order)
                 }
               ]

      assert Enum.map(response["included"], &{&1["type"], &1["id"]}) == [
               {"runs", retry.id},
               {"work-orders", retried.id},
               {"runs", old_run.id},
               {"work-orders", old_work_order.id}
             ]
    end

    test "breaks a tie on the same time by id", context do
      at = ago(1, :hour)

      [low, high] =
        for(_ <- 1..2, do: work_order(context, context.busy, :success, at))
        |> Enum.sort_by(& &1.id)

      [_, run_high] =
        [run(context, low, :success, at), run(context, high, :success, at)]
        |> Enum.sort_by(& &1.id)

      [busy | _] = list(context, "last_run,last_work_order")["data"]

      assert busy["relationships"]["last_run"] == to_one("runs", run_high)

      assert busy["relationships"]["last_work_order"] ==
               to_one("work-orders", high)
    end
  end

  defp list(%{conn: conn, project: project}, include) do
    query = if include, do: [include: include], else: []

    conn
    |> get(~p"/api/v3/projects/#{project}/workflows?#{query}")
    |> json_response(200)
  end

  defp included(response),
    do: Map.new(response["included"], &{{&1["type"], &1["id"]}, &1})

  # The window starts 30 days before the request was answered.
  defp since(response, before) do
    [since] =
      response["included"]
      |> Enum.filter(&(&1["type"] == "workflow-stats"))
      |> Enum.map(& &1["attributes"]["since"])
      |> Enum.uniq()

    {:ok, at, 0} = DateTime.from_iso8601(since)
    assert DateTime.diff(at, DateTime.add(before, -30, :day), :second) in 0..5
    since
  end

  defp work_order(context, workflow, state, last_activity, attrs \\ []) do
    insert(
      :workorder,
      [
        workflow: workflow,
        trigger: hd(workflow.triggers),
        dataclip: context.dataclip,
        state: state,
        inserted_at: last_activity,
        last_activity: last_activity
      ] ++ attrs
    )
  end

  defp run(
         context,
         work_order,
         state \\ :success,
         inserted_at \\ ago(1, :hour),
         attrs \\ []
       ) do
    insert(
      :run,
      [
        work_order: work_order,
        starting_trigger: work_order.trigger,
        dataclip: context.dataclip,
        state: state,
        inserted_at: inserted_at
      ] ++ attrs
    )
  end

  defp ago(n, unit), do: DateTime.add(DateTime.utc_now(), -n, unit)

  defp iso(at), do: DateTime.to_iso8601(at)

  defp to_one(type, record),
    do: %{"data" => %{"type" => type, "id" => record.id}}
end
