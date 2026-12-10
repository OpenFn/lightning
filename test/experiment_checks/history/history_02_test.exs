defmodule LightningWeb.ExperimentChecks.History.History02Test do
  @moduledoc """
  HISTORY-02: Viewer can see a work order's runs and steps.

  Frozen black-box checks, written from the API spec only.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  defp api(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(api(conn), user), user}
  end

  # A work order holding two runs; the newer one has two steps.
  defp history_in(project) do
    trigger = build(:trigger, type: :webhook)
    [job_a, job_b] = build_list(2, :job)

    workflow =
      build(:workflow, project: project)
      |> with_job(job_a)
      |> with_job(job_b)
      |> with_trigger(trigger)
      |> with_edge({trigger, job_a})
      |> with_edge({job_a, job_b})
      |> insert()

    trigger = Repo.reload!(trigger)
    [job_a, job_b] = Repo.reload!([job_a, job_b])
    input = insert(:dataclip, project: project)
    now = DateTime.utc_now()

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: input,
        state: :failed
      )

    older =
      insert(:run,
        work_order: work_order,
        starting_trigger: trigger,
        dataclip: input,
        state: :failed,
        inserted_at: DateTime.add(now, -60, :second)
      )

    newer =
      insert(:run,
        work_order: work_order,
        starting_trigger: trigger,
        dataclip: input,
        state: :failed,
        inserted_at: now
      )

    middle = insert(:dataclip, project: project, type: :step_result)

    step_a =
      insert(:step,
        job: job_a,
        input_dataclip: input,
        output_dataclip: middle,
        exit_reason: "success",
        started_at: DateTime.add(now, 1, :second),
        finished_at: DateTime.add(now, 2, :second)
      )

    step_b =
      insert(:step,
        job: job_b,
        input_dataclip: middle,
        exit_reason: "fail",
        started_at: DateTime.add(now, 3, :second),
        finished_at: DateTime.add(now, 4, :second)
      )

    insert(:run_step, run: newer, step: step_a)
    insert(:run_step, run: newer, step: step_b)

    # Noise: another work order with its own run.
    other_wo =
      insert(:workorder, workflow: workflow, trigger: trigger, dataclip: input)

    insert(:run,
      work_order: other_wo,
      starting_trigger: trigger,
      dataclip: input,
      state: :success
    )

    %{
      work_order: work_order,
      older: older,
      newer: newer,
      step_a: step_a,
      step_b: step_b,
      job_a: job_a,
      job_b: job_b
    }
  end

  setup %{conn: conn} do
    project = insert(:project)
    {viewer, _} = member(conn, project, :viewer)

    Map.merge(
      %{conn: conn, project: project, viewer: viewer},
      history_in(project)
    )
  end

  @tag story: "HISTORY-02", story_line: "story"
  test "HISTORY-02 story a viewer sees a work order's runs and each run's steps",
       %{viewer: viewer, project: project} = ctx do
    runs =
      viewer
      |> get(
        "/api/projects/#{project.id}/runs?work_order_id=#{ctx.work_order.id}"
      )
      |> json_response(200)

    # Newest first by inserted_at.
    assert Enum.map(runs["data"], & &1["id"]) == [ctx.newer.id, ctx.older.id]

    for run <- runs["data"] do
      assert run["type"] == "runs"
      assert run["attributes"]["state"] == "failed"
    end

    steps =
      viewer
      |> get("/api/runs/#{ctx.newer.id}/steps")
      |> json_response(200)

    # In the order they ran.
    assert Enum.map(steps["data"], & &1["id"]) == [ctx.step_a.id, ctx.step_b.id]

    [first, second] = steps["data"]
    assert first["type"] == "steps"
    assert first["attributes"]["job_id"] == ctx.job_a.id
    assert first["attributes"]["exit_reason"] == "success"

    assert first["attributes"]["input_dataclip_id"] ==
             ctx.step_a.input_dataclip_id

    assert first["attributes"]["output_dataclip_id"] ==
             ctx.step_a.output_dataclip_id

    assert second["attributes"]["job_id"] == ctx.job_b.id
    assert second["attributes"]["exit_reason"] == "fail"

    # And the work order itself is readable.
    wo =
      viewer
      |> get("/api/projects/#{project.id}/work_orders/#{ctx.work_order.id}")
      |> json_response(200)

    assert wo["data"]["id"] == ctx.work_order.id
  end

  @tag story: "HISTORY-02", story_line: "cross:role.none"
  test "HISTORY-02 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project} = ctx do
    stranger = assign_bearer(api(conn), insert(:user))

    stranger
    |> get("/api/projects/#{project.id}/runs?work_order_id=#{ctx.work_order.id}")
    |> assert_problem(403, :forbidden)

    stranger
    |> get("/api/runs/#{ctx.newer.id}/steps")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-02", story_line: "cross:auth.mfa_missing"
  test "HISTORY-02 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    history = history_in(guarded)
    {viewer, _} = member(conn, guarded, :viewer)

    viewer
    |> get(
      "/api/projects/#{guarded.id}/runs?work_order_id=#{history.work_order.id}"
    )
    |> assert_problem(403, :forbidden)

    viewer
    |> get("/api/runs/#{history.newer.id}/steps")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-02", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-02 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    history = history_in(doomed)
    {viewer, _} = member(conn, doomed, :viewer)

    viewer
    |> get(
      "/api/projects/#{doomed.id}/runs?work_order_id=#{history.work_order.id}"
    )
    |> assert_problem(409, :scheduled_for_deletion)

    # No project in the path: any refusal will do, but not the steps.
    steps = get(viewer, "/api/runs/#{history.newer.id}/steps")
    assert steps.status in [403, 404, 409]
  end

  @tag story: "HISTORY-02", story_line: "cross:auth.missing_grant"
  test "HISTORY-02 cross:auth.missing_grant a token without projects:write is refused",
       %{conn: conn, project: project} = ctx do
    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    [
      get(
        token_conn,
        "/api/projects/#{project.id}/runs?work_order_id=#{ctx.work_order.id}"
      ),
      get(
        token_conn,
        "/api/runs?project_id=#{project.id}&work_order_id=#{ctx.work_order.id}"
      )
    ]
    |> assert_refused_for_scope("projects:write")
  end
end
