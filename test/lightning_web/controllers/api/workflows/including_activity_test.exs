defmodule LightningWeb.API.Workflows.IncludingActivityTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  alias Lightning.DashboardStats

  # Every request here is for the 2026-12-01 version.
  setup %{conn: conn},
    do: %{conn: put_req_header(conn, "lightning-api-version", "2026-12-01")}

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

  describe "listing with stats and last_work_order" do
    test "puts each workflow's counts and latest work order, with its trigger and input, in included",
         context do
      %{busy: busy, idle: idle} = context

      work_order =
        work_order(context, busy, :failed, ago(2, :hour),
          inserted_at: ago(3, :hour),
          updated_at: ago(2, :hour)
        )

      # Made by hand, with no input kept.
      manual =
        insert(:simple_workflow, project: context.project, name: "c manual")

      by_hand =
        work_order(context, manual, :success, ago(1, :hour),
          trigger: nil,
          dataclip: nil
        )

      before = DateTime.utc_now()
      response = list(context, "stats,last_work_order")
      since = since(response, before)

      assert response["data"] |> Enum.map(& &1["relationships"]) == [
               %{
                 "project" => to_one("projects", context.project),
                 "stats" => to_one("workflow-stats", busy),
                 "last_work_order" => to_one("work-orders", work_order)
               },
               %{
                 "project" => to_one("projects", context.project),
                 "stats" => to_one("workflow-stats", idle),
                 "last_work_order" => %{"data" => nil}
               },
               %{
                 "project" => to_one("projects", context.project),
                 "stats" => to_one("workflow-stats", manual),
                 "last_work_order" => to_one("work-orders", by_hand)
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
                 "type" => "work-orders",
                 "id" => work_order.id,
                 "attributes" => %{
                   "state" => "failed",
                   "inserted_at" => iso(work_order.inserted_at),
                   "updated_at" => iso(work_order.updated_at),
                   "last_activity" => iso(work_order.last_activity)
                 },
                 "relationships" => %{
                   "workflow" => to_one("workflows", busy),
                   "trigger" => to_one("triggers", hd(busy.triggers)),
                   "dataclip" => to_one("dataclips", context.dataclip)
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
               },
               %{
                 "type" => "workflow-stats",
                 "id" => manual.id,
                 "attributes" => %{
                   "work_orders_count" => 1,
                   "failed_work_orders_count" => 0,
                   "since" => since
                 }
               },
               %{
                 "type" => "work-orders",
                 "id" => by_hand.id,
                 "attributes" => %{
                   "state" => "success",
                   "inserted_at" => iso(by_hand.inserted_at),
                   "updated_at" => iso(by_hand.updated_at),
                   "last_activity" => iso(by_hand.last_activity)
                 },
                 "relationships" => %{
                   "workflow" => to_one("workflows", manual),
                   "trigger" => %{"data" => nil},
                   "dataclip" => %{"data" => nil}
                 }
               }
             ]

      assert response["links"]["self"] =~ "include=stats%2Clast_work_order"
    end

    test "each comes alone, and none comes unless asked for", context do
      work_order(context, context.busy, :success, ago(1, :hour))

      for {include, names, types} <- [
            {nil, ["project"], []},
            {"triggers", ["project", "triggers"], ["triggers", "triggers"]},
            {"stats", ["project", "stats"],
             ["workflow-stats", "workflow-stats"]},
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

    test "picks the work order with the latest activity ever, one retried since and one older than 30 days included",
         context do
      %{busy: busy, idle: idle} = context

      old = work_order(context, idle, :success, ago(60, :day))

      work_order(context, busy, :failed, ago(3, :day))

      # Made first, but a retry since brought its activity forward.
      retried =
        work_order(context, busy, :success, ago(1, :hour),
          inserted_at: ago(5, :day)
        )

      work_order(context, busy, :pending, ago(2, :hour),
        inserted_at: ago(1, :day)
      )

      # Another project's newer work order never shows.
      other = insert(:simple_workflow)

      work_order(
        %{context | dataclip: insert(:dataclip)},
        other,
        :success,
        ago(1, :minute)
      )

      response = list(context, "last_work_order")

      assert Enum.map(response["data"], & &1["relationships"]["last_work_order"]) ==
               [to_one("work-orders", retried), to_one("work-orders", old)]

      assert Enum.map(response["included"], &{&1["type"], &1["id"]}) == [
               {"work-orders", retried.id},
               {"work-orders", old.id}
             ]
    end

    test "breaks a tie on the same activity by id", context do
      at = ago(1, :hour)

      [_, high] =
        for(_ <- 1..2, do: work_order(context, context.busy, :success, at))
        |> Enum.sort_by(& &1.id)

      [busy | _] = list(context, "last_work_order")["data"]

      assert busy["relationships"]["last_work_order"] ==
               to_one("work-orders", high)
    end
  end

  defp list(%{conn: conn, project: project}, include) do
    query = if include, do: [include: include], else: []

    conn
    |> get(~p"/api/projects/#{project}/workflows?#{query}")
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

  defp ago(n, unit), do: DateTime.add(DateTime.utc_now(), -n, unit)

  defp iso(at), do: DateTime.to_iso8601(at)

  defp to_one(type, record),
    do: %{"data" => %{"type" => type, "id" => record.id}}
end
