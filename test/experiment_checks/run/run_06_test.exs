defmodule LightningWeb.ExperimentChecks.Run.Run06Test do
  @moduledoc """
  Frozen checks for RUN-06: a viewer can inspect a run's logs, input and
  output.

  Routes: `GET /api/runs/:id`, `GET /api/projects/:project_id/runs/:id`,
  `GET /api/runs/:id/steps`, `GET /api/log_lines`, `GET /api/dataclips/:id`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Workflows.Snapshot

  @prefix "/api"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    assign_bearer(conn, user)
  end

  defp problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["code"] == code
    body
  end

  # A run with one finished step: input and output dataclips and a log line.
  defp run_with_step(project, run_state \\ :success) do
    trigger = build(:trigger, type: :webhook, enabled: true)
    job = build(:job)

    workflow =
      build(:workflow, project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job})
      |> insert()
      |> with_snapshot()

    snapshot = Snapshot.get_current_for(workflow)
    [job] = workflow.jobs
    [trigger] = workflow.triggers

    input =
      insert(:dataclip,
        project: project,
        type: :http_request,
        body: %{"patient" => "in"}
      )

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"data" => %{"patient" => "out"}}
      )

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: input,
        snapshot: snapshot
      )

    run =
      insert(:run,
        work_order: work_order,
        dataclip: input,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: run_state,
        started_at: DateTime.utc_now()
      )

    step =
      insert(:step,
        job: job,
        input_dataclip: input,
        output_dataclip: output,
        snapshot: snapshot,
        exit_reason: "success",
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(),
        runs: [run]
      )

    log =
      insert(:log_line,
        run: run,
        step: step,
        message: "fetched patient",
        level: :info
      )

    %{run: run, step: step, input: input, output: output, log: log}
  end

  @tag story: "RUN-06", story_line: "story"
  test "RUN-06 story a viewer inspects a run's state, steps, logs, input and output",
       %{conn: conn} do
    project = insert(:project)

    %{run: run, step: step, input: input, output: output} =
      run_with_step(project)

    conn = member(conn, project, :viewer)

    assert %{
             "data" => %{"type" => "runs", "id" => run_id, "attributes" => attrs}
           } =
             conn |> get("#{@prefix}/runs/#{run.id}") |> json_response(200)

    assert run_id == run.id
    assert attrs["state"] == "success"

    assert %{"data" => [step_doc]} =
             conn |> get("#{@prefix}/runs/#{run.id}/steps") |> json_response(200)

    assert step_doc["type"] == "steps"
    assert step_doc["id"] == step.id
    assert step_doc["attributes"]["input_dataclip_id"] == input.id
    assert step_doc["attributes"]["output_dataclip_id"] == output.id

    assert %{"data" => logs} =
             conn
             |> get("#{@prefix}/log_lines?run_id=#{run.id}")
             |> json_response(200)

    assert Enum.map(logs, & &1["attributes"]["message"]) == ["fetched patient"]

    assert %{
             "data" => %{
               "type" => "dataclips",
               "id" => out_id,
               "attributes" => out
             }
           } =
             conn
             |> get("#{@prefix}/dataclips/#{output.id}")
             |> json_response(200)

    assert out_id == output.id
    assert out["body"] == %{"data" => %{"patient" => "out"}}

    assert %{"data" => %{"attributes" => in_attrs}} =
             conn
             |> get("#{@prefix}/dataclips/#{input.id}")
             |> json_response(200)

    assert in_attrs["type"] == "http_request"
    assert in_attrs["body"]["data"] == %{"patient" => "in"}
  end

  @tag story: "RUN-06", story_line: "req:2"
  test "RUN-06 req:2 while a run is in progress, a new read shows what it has logged since",
       %{conn: conn} do
    project = insert(:project)
    %{run: run, step: step} = run_with_step(project, :started)
    conn = member(conn, project, :viewer)

    assert %{"data" => %{"attributes" => %{"state" => "started"}}} =
             conn |> get("#{@prefix}/runs/#{run.id}") |> json_response(200)

    path = "#{@prefix}/log_lines?run_id=#{run.id}"
    assert %{"data" => [_]} = conn |> get(path) |> json_response(200)

    insert(:log_line,
      run: run,
      step: step,
      message: "still going",
      level: :info,
      timestamp: DateTime.add(DateTime.utc_now(), 60, :second)
    )

    assert %{"data" => logs} = conn |> get(path) |> json_response(200)

    assert "still going" in Enum.map(logs, & &1["attributes"]["message"])
    assert length(logs) == 2
  end

  @tag story: "RUN-06", story_line: "cross:role.none"
  test "RUN-06 cross:role.none a caller who is not a collaborator gets 403 for the run, its steps, logs and dataclips",
       %{conn: conn} do
    project = insert(:project)
    %{run: run, output: output} = run_with_step(project)
    conn = assign_bearer(conn, insert(:user))

    for path <- [
          "#{@prefix}/runs/#{run.id}",
          "#{@prefix}/projects/#{project.id}/runs/#{run.id}",
          "#{@prefix}/runs/#{run.id}/steps",
          "#{@prefix}/log_lines?project_id=#{project.id}&run_id=#{run.id}",
          "#{@prefix}/dataclips/#{output.id}"
        ] do
      conn |> get(path) |> problem(403, "forbidden")
    end
  end

  @tag story: "RUN-06", story_line: "cross:auth.mfa_missing"
  test "RUN-06 cross:auth.mfa_missing a viewer without MFA on a project that requires it gets 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    %{run: run, output: output} = run_with_step(project)
    conn = member(conn, project, :viewer)

    for path <- [
          "#{@prefix}/runs/#{run.id}",
          "#{@prefix}/projects/#{project.id}/runs/#{run.id}",
          "#{@prefix}/runs/#{run.id}/steps",
          "#{@prefix}/log_lines?project_id=#{project.id}&run_id=#{run.id}",
          "#{@prefix}/dataclips/#{output.id}"
        ] do
      conn |> get(path) |> problem(403, "forbidden")
    end
  end

  @tag story: "RUN-06", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-06 cross:project.scheduled_for_deletion reading a run under a project scheduled for deletion is 409",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    %{run: run} = run_with_step(project)
    conn = member(conn, project, :viewer)

    conn
    |> get("#{@prefix}/projects/#{project.id}/runs/#{run.id}")
    |> problem(409, "scheduled_for_deletion")
  end

  @tag story: "RUN-06", story_line: "cross:auth.missing_grant"
  test "RUN-06 cross:auth.missing_grant a service account token without projects:write is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    %{run: run} = run_with_step(project)
    {conn, _account} = with_service_account(conn, ["users:read"])

    for path <- [
          "#{@prefix}/runs/#{run.id}",
          "#{@prefix}/log_lines?project_id=#{project.id}&run_id=#{run.id}"
        ] do
      body = conn |> get(path) |> problem(403, "insufficient_scope")
      assert body["scope"] == "projects:write"
    end
  end
end
