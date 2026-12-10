defmodule LightningWeb.API.V3.Monitor.ProjectRunsTest do
  @moduledoc """
  A project's runs and errors over a period the reader chooses: finished runs
  by state, in buckets, across every workflow in the project.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(viewer),
      project: project,
      first: insert(:simple_workflow, project: project),
      second: insert(:simple_workflow, project: project)
    }
  end

  defp run(workflow, state, at) do
    trigger = hd(workflow.triggers)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: insert(:dataclip),
        state: :success,
        last_activity: at
      )

    insert(:run,
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: insert(:dataclip),
      state: state,
      inserted_at: at
    )
  end

  defp totals(buckets, state), do: Enum.sum_by(buckets, & &1[state])

  test "counts every workflow's finished runs, and only this project's", %{
    conn: conn,
    project: project,
    first: first,
    second: second
  } do
    an_hour_ago = DateTime.add(DateTime.utc_now(), -1, :hour)

    run(first, :success, an_hour_ago)
    run(first, :failed, an_hour_ago)
    run(second, :crashed, an_hour_ago)
    run(second, :started, an_hour_ago)
    run(insert(:simple_workflow), :failed, an_hour_ago)

    conn = get(conn, ~p"/api/v3/projects/#{project}/health/runs")
    body = json_response(conn, 200)

    assert get_resp_header(conn, "vary") == ["x-timezone"]
    assert body["timezone"] == "Etc/UTC"
    assert body["bucket_hours"] == 12
    assert length(body["buckets"]) == 15

    assert hd(body["buckets"]) |> Map.keys() |> Enum.sort() ==
             ~w(at cancelled crashed exception failed killed lost success)

    assert {totals(body["buckets"], "success"),
            totals(body["buckets"], "failed"),
            totals(body["buckets"], "crashed")} == {1, 1, 1}
  end

  test "the period can be changed, and decides the buckets and what is counted",
       %{conn: conn, project: project, first: first} do
    run(first, :failed, DateTime.add(DateTime.utc_now(), -3, :day))

    for {days, bucket_hours, count, failed} <- [
          {"1", 2, 13, 0},
          {"7", 12, 15, 1},
          {"30", 24, 31, 1}
        ] do
      body =
        conn
        |> get(~p"/api/v3/projects/#{project}/health/runs?days=#{days}")
        |> json_response(200)

      assert {body["bucket_hours"], length(body["buckets"]),
              totals(body["buckets"], "failed")} ==
               {bucket_hours, count, failed},
             "days=#{days}"
    end
  end

  test "cuts the buckets on the reader's timezone", %{
    conn: conn,
    project: project
  } do
    body =
      conn
      |> put_req_header("x-timezone", "Africa/Nairobi")
      |> get(~p"/api/v3/projects/#{project}/health/runs?days=30")
      |> json_response(200)

    {:ok, from, 0} = DateTime.from_iso8601(body["window"]["from"])
    local = DateTime.shift_zone!(from, "Africa/Nairobi")

    assert {body["timezone"], local.hour, local.minute} ==
             {"Africa/Nairobi", 0, 0}
  end

  test "refuses a period other than 1, 7 or 30, then a timezone it doesn't know",
       %{conn: conn, project: project} do
    conn
    |> put_req_header("x-timezone", "Mars/Olympus")
    |> get(~p"/api/v3/projects/#{project}/health/runs?days=14")
    |> assert_problem(400, :invalid_parameter, [
      %{"parameter" => "days", "code" => "not_allowed", "detail" => "is invalid"}
    ])

    conn
    |> put_req_header("x-timezone", "Mars/Olympus")
    |> get(~p"/api/v3/projects/#{project}/health/runs")
    |> assert_problem(400, :invalid_header, [
      %{
        "header" => "x-timezone",
        "code" => "not_allowed",
        "detail" => "is invalid"
      }
    ])
  end
end
