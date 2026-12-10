defmodule LightningWeb.API.V3.Monitor.CanvasStepsTest do
  @moduledoc """
  A workflow's run statistics over a period, per job, for the canvas: how
  often each job ran and how each step ended.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:complex_workflow, project: project)

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(viewer),
      project: project,
      workflow: workflow
    }
  end

  defp run_with_steps(workflow, steps, at \\ DateTime.utc_now()) do
    trigger = hd(workflow.triggers)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: insert(:dataclip),
        state: :failed,
        last_activity: at
      )

    insert(:run,
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: insert(:dataclip),
      state: :failed,
      steps:
        for {job, exit_reason} <- steps do
          build(:step,
            job: job,
            input_dataclip: build(:dataclip),
            exit_reason: exit_reason,
            inserted_at: at
          )
        end
    )
  end

  defp zero do
    Map.new(
      ~w(success fail crash cancel kill exception lost pending),
      &{&1, 0}
    )
  end

  test "counts each job's steps by how they ended, busiest job first", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    [a, b | _] = workflow.jobs

    run_with_steps(workflow, [{a, "success"}, {b, "fail"}])
    run_with_steps(workflow, [{a, "success"}, {b, "success"}])
    run_with_steps(workflow, [{a, "crash"}, {b, nil}])

    body =
      conn
      |> get(~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/steps")
      |> json_response(200)

    {:ok, from, 0} = DateTime.from_iso8601(body["window"]["from"])
    {:ok, to, 0} = DateTime.from_iso8601(body["window"]["to"])
    assert DateTime.diff(to, from, :day) == 7

    assert Enum.sort_by(body["jobs"], & &1["job_id"]) ==
             Enum.sort_by(
               [
                 %{
                   "job_id" => a.id,
                   "total" => 3,
                   "counts" => %{zero() | "success" => 2, "crash" => 1}
                 },
                 %{
                   "job_id" => b.id,
                   "total" => 3,
                   "counts" => %{
                     zero()
                     | "success" => 1,
                       "fail" => 1,
                       "pending" => 1
                   }
                 }
               ],
               & &1["job_id"]
             )
  end

  test "the period decides which steps count", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    [a | _] = workflow.jobs

    run_with_steps(
      workflow,
      [{a, "fail"}],
      DateTime.add(DateTime.utc_now(), -3, :day)
    )

    for {days, jobs} <- [{"1", 0}, {"7", 1}, {"30", 1}] do
      body =
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/steps?days=#{days}"
        )
        |> json_response(200)

      assert length(body["jobs"]) == jobs, "days=#{days}"
    end
  end

  test "a period other than 1, 7 or 30 days is 400", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    conn
    |> get(
      ~p"/api/v3/projects/#{project}/workflows/#{workflow}/health/steps?days=90"
    )
    |> assert_problem(400, :invalid_parameter, [
      %{"parameter" => "days", "code" => "not_allowed", "detail" => "is invalid"}
    ])
  end
end
