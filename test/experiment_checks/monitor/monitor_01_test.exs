defmodule LightningWeb.ExperimentChecks.Monitor.Monitor01Test do
  @moduledoc """
  Frozen checks for MONITOR-01: a viewer can see a workflow's health.

  Per workflow the health routes (web app session) answer; the project summary
  is the workflow list with `include=stats` (bearer token).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_run: 3]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Workflows.Snapshot

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project)
    conn = put_req_header(conn, "accept", "application/json")

    %{conn: conn, viewer: viewer, project: project, workflow: workflow}
  end

  defp health(conn, user, project_id, workflow_id, slice, params \\ %{}) do
    conn
    |> log_in_user(user)
    |> get(
      "/api/projects/#{project_id}/workflows/#{workflow_id}/health/#{slice}",
      params
    )
  end

  defp work_order(workflow, attrs) do
    trigger = hd(workflow.triggers)

    insert(
      :workorder,
      Keyword.merge(
        [workflow: workflow, trigger: trigger, dataclip: insert(:dataclip)],
        attrs
      )
    )
  end

  defp failed_work_order(workflow, snapshot, job, exit_reason, error_type) do
    trigger = hd(workflow.triggers)
    wo = work_order(workflow, state: :failed)

    insert(:run,
      work_order: wo,
      starting_trigger: trigger,
      dataclip: insert(:dataclip),
      state: :failed,
      steps: [
        build(:step,
          job: job,
          snapshot: snapshot,
          input_dataclip: build(:dataclip),
          exit_reason: exit_reason,
          error_type: error_type
        )
      ]
    )

    wo
  end

  @tag story: "MONITOR-01", story_line: "story"
  test "MONITOR-01 story a viewer can see a workflow's health", %{
    conn: conn,
    viewer: viewer,
    project: project,
    workflow: workflow
  } do
    work_order(workflow, state: :success)
    work_order(workflow, state: :crashed)

    outcomes =
      conn
      |> health(viewer, project.id, workflow.id, "outcomes")
      |> json_response(200)

    assert %{"from" => _, "to" => _} = outcomes["window"]
    assert outcomes["counts"]["success"] == 1
    assert outcomes["counts"]["crashed"] == 1

    assert %{"signatures" => signatures} =
             conn
             |> health(viewer, project.id, workflow.id, "failures")
             |> json_response(200)

    assert is_list(signatures)

    assert %{"buckets" => buckets} =
             conn
             |> health(viewer, project.id, workflow.id, "runs")
             |> json_response(200)

    assert is_list(buckets) and buckets != []
  end

  @tag story: "MONITOR-01", story_line: "req:1"
  test "MONITOR-01 req:1 outcomes over time and the most common failures with clear counts",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    {:ok, snapshot} = Snapshot.create(workflow)
    [job | _] = workflow.jobs

    failed_work_order(workflow, snapshot, job, "fail", "RuntimeError")
    failed_work_order(workflow, snapshot, job, "fail", "RuntimeError")
    failed_work_order(workflow, snapshot, job, "crash", "TypeError")
    work_order(workflow, state: :success)

    # Outside the default 7-day window: counted only with days=30.
    work_order(workflow,
      state: :success,
      last_activity: DateTime.add(DateTime.utc_now(), -10 * 86_400, :second)
    )

    outcomes =
      conn
      |> health(viewer, project.id, workflow.id, "outcomes")
      |> json_response(200)

    for state <-
          ~w(success failed crashed cancelled killed exception lost rejected) do
      assert is_integer(outcomes["counts"][state]),
             "#{state} is missing from counts"
    end

    assert outcomes["counts"]["success"] == 1
    assert outcomes["counts"]["failed"] == 3

    month =
      conn
      |> health(viewer, project.id, workflow.id, "outcomes", %{"days" => "30"})
      |> json_response(200)

    assert month["counts"]["success"] == 2

    failures =
      conn
      |> health(viewer, project.id, workflow.id, "failures")
      |> json_response(200)

    assert [first, second] = failures["signatures"]

    assert %{
             "count" => 2,
             "exit_reason" => "fail",
             "error_type" => "RuntimeError"
           } = first

    assert first["job_id"] == job.id
    assert first["step_name"] == job.name

    assert %{"count" => 1, "exit_reason" => "crash", "error_type" => "TypeError"} =
             second
  end

  @tag story: "MONITOR-01", story_line: "req:2"
  test "MONITOR-01 req:2 health is available per workflow and as a project summary on the workflow list",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    other = insert(:simple_workflow, project: project)

    work_order(workflow, state: :success)
    work_order(workflow, state: :failed)
    work_order(other, state: :success)

    # Per workflow
    assert %{"counts" => %{"success" => 1, "failed" => 1}} =
             conn
             |> health(viewer, project.id, workflow.id, "outcomes")
             |> json_response(200)

    # Project summary on the workflow list
    body =
      conn
      |> assign_bearer(viewer)
      |> get("/api/projects/#{project.id}/workflows", %{"include" => "stats"})
      |> json_response(200)

    stats = Map.new(body["workflows"], &{&1["id"], &1["stats"]})

    assert %{"work_orders" => %{"success" => 1, "failed" => 1}} =
             stats[workflow.id]

    assert stats[workflow.id]["work_orders_count"] == 2
    assert stats[workflow.id]["failed_work_orders_count"] == 1
    assert %{"work_orders" => %{"success" => 1, "failed" => 0}} = stats[other.id]
    assert stats[other.id]["work_orders_count"] == 1
  end

  @tag story: "MONITOR-01", story_line: "cross:role.none"
  test "MONITOR-01 cross:role.none a non-collaborator is refused a workflow's health",
       %{conn: conn, project: project, workflow: workflow} do
    stranger = insert(:user)

    for slice <- ~w(outcomes failures runs) do
      conn
      |> health(stranger, project.id, workflow.id, slice)
      |> assert_problem(403, :forbidden, [])
    end
  end

  @tag story: "MONITOR-01", story_line: "cross:auth.mfa_missing"
  test "MONITOR-01 cross:auth.mfa_missing a member without MFA on a project requiring it is refused",
       %{conn: conn} do
    unenrolled = insert(:user, mfa_enabled: false)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: unenrolled, role: :viewer}]
      )

    workflow = insert(:simple_workflow, project: project)

    conn
    |> health(unenrolled, project.id, workflow.id, "outcomes")
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "MONITOR-01", story_line: "cross:project.scheduled_for_deletion"
  test "MONITOR-01 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion:
        DateTime.utc_now()
        |> DateTime.add(86_400, :second)
        |> DateTime.truncate(:second)
    )
    |> Lightning.Repo.update!()

    conn
    |> health(viewer, project.id, workflow.id, "outcomes")
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  @tag story: "MONITOR-01", story_line: "cross:auth.missing_grant"
  test "MONITOR-01 cross:auth.missing_grant a token without projects:write is refused the project summary",
       %{conn: conn, project: project, workflow: workflow} do
    insert_run(workflow, [state: :success], state: :success)
    {conn, _account} = with_service_account(conn, ["collections:write"])

    conn
    |> get("/api/projects/#{project.id}/workflows", %{"include" => "stats"})
    |> assert_refused_for_scope("projects:write")
  end
end
