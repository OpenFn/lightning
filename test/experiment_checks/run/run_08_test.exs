defmodule LightningWeb.ExperimentChecks.Run.Run08Test do
  @moduledoc """
  Frozen checks for RUN-08: an editor can retry a run from a chosen step.

  Route: `POST /api/runs/:id/retries` with `{"step_id": …}`.
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]

  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.Workflows.Snapshot

  @prefix "/api"

  setup [:stub_rate_limiter_ok, :stub_usage_limiter_ok]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp json_post(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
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

  defp wiped_dataclip(project) do
    insert(:dataclip,
      project: project,
      type: :step_result,
      body: nil,
      wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
    )
  end

  # A failed run over trigger -> first -> second. The second step's input is
  # the first step's output, `middle`, unless `middle:` says otherwise.
  defp failed_run(project, opts \\ []) do
    trigger = build(:trigger, type: :webhook, enabled: true)
    job_a = build(:job, name: "first")
    job_b = build(:job, name: "second")

    workflow =
      build(:workflow, project: project)
      |> with_trigger(trigger)
      |> with_job(job_a)
      |> with_job(job_b)
      |> with_edge({trigger, job_a})
      |> with_edge({job_a, job_b})
      |> insert()
      |> with_snapshot()

    snapshot = Snapshot.get_current_for(workflow)
    [trigger] = workflow.triggers
    job_a = Enum.find(workflow.jobs, &(&1.name == "first"))
    job_b = Enum.find(workflow.jobs, &(&1.name == "second"))

    input =
      insert(:dataclip,
        project: project,
        type: :http_request,
        body: %{"patient" => "in"}
      )

    middle =
      Keyword.get_lazy(opts, :middle, fn ->
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: %{"data" => %{"patient" => "middle"}}
        )
      end)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: input,
        snapshot: snapshot,
        state: :failed
      )

    run =
      insert(:run,
        work_order: work_order,
        dataclip: input,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: :failed,
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now()
      )

    _first =
      insert(:step,
        job: job_a,
        input_dataclip: input,
        output_dataclip: middle,
        snapshot: snapshot,
        exit_reason: "success",
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(),
        runs: [run]
      )

    second =
      insert(:step,
        job: job_b,
        input_dataclip: middle,
        snapshot: snapshot,
        exit_reason: "fail",
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(),
        runs: [run]
      )

    %{run: run, work_order: work_order, step: second, job: job_b, middle: middle}
  end

  defp run_count(work_order) do
    Repo.aggregate(
      from(r in Run, where: r.work_order_id == ^work_order.id),
      :count
    )
  end

  @tag story: "RUN-08", story_line: "story"
  test "RUN-08 story an editor retries a run from a chosen step and gets a new run",
       %{conn: conn} do
    project = insert(:project)
    %{run: run, step: step} = failed_run(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, "#{@prefix}/runs/#{run.id}/retries", %{
        "step_id" => step.id
      })

    assert %{"data" => %{"type" => "runs", "id" => new_id}} =
             json_response(conn, 201)

    assert new_id != run.id
    assert %Run{} = Repo.get(Run, new_id)
  end

  @tag story: "RUN-08", story_line: "req:1"
  test "RUN-08 req:1 the retry uses that step's original input and adds a run to the same work order",
       %{conn: conn} do
    project = insert(:project)

    %{run: run, step: step, job: job, middle: middle, work_order: work_order} =
      failed_run(project)

    conn = member(conn, project, :editor)

    conn =
      json_post(conn, "#{@prefix}/runs/#{run.id}/retries", %{
        "step_id" => step.id
      })

    assert %{"data" => %{"id" => new_id}} = json_response(conn, 201)

    new_run = Repo.get!(Run, new_id)
    assert new_run.work_order_id == work_order.id
    assert new_run.dataclip_id == middle.id
    assert new_run.starting_job_id == job.id
    assert run_count(work_order) == 2
  end

  @tag story: "RUN-08", story_line: "req:2"
  test "RUN-08 req:2 the retry is refused 422 dataclip_wiped when that input has been erased",
       %{conn: conn} do
    project = insert(:project)

    %{run: run, step: step, work_order: work_order} =
      failed_run(project, middle: wiped_dataclip(project))

    conn = member(conn, project, :editor)

    body =
      conn
      |> json_post("#{@prefix}/runs/#{run.id}/retries", %{"step_id" => step.id})
      |> problem(422, "invalid")

    assert "dataclip_wiped" in Enum.map(body["errors"] || [], & &1["code"])
    assert run_count(work_order) == 1
  end

  @tag story: "RUN-08", story_line: "scen:project.zero_persistence"
  test "RUN-08 scen:project.zero_persistence in a project that keeps no input or output data every retry is refused",
       %{conn: conn} do
    project = insert(:project, retention_policy: :erase_all)
    %{run: run, step: step, work_order: work_order} = failed_run(project)
    conn = member(conn, project, :editor)

    body =
      conn
      |> json_post("#{@prefix}/runs/#{run.id}/retries", %{"step_id" => step.id})
      |> problem(422, "invalid")

    assert "dataclip_wiped" in Enum.map(body["errors"] || [], & &1["code"])
    assert run_count(work_order) == 1
  end

  @tag story: "RUN-08", story_line: "cross:role.none"
  test "RUN-08 cross:role.none a caller who is not a collaborator is refused 403 and no run is added",
       %{conn: conn} do
    project = insert(:project)
    %{run: run, step: step, work_order: work_order} = failed_run(project)
    conn = assign_bearer(conn, insert(:user))

    conn
    |> json_post("#{@prefix}/runs/#{run.id}/retries", %{"step_id" => step.id})
    |> problem(403, "forbidden")

    assert run_count(work_order) == 1
  end

  @tag story: "RUN-08", story_line: "cross:auth.mfa_missing"
  test "RUN-08 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    %{run: run, step: step, work_order: work_order} = failed_run(project)
    conn = member(conn, project, :editor)

    conn
    |> json_post("#{@prefix}/runs/#{run.id}/retries", %{"step_id" => step.id})
    |> problem(403, "forbidden")

    assert run_count(work_order) == 1
  end

  @tag story: "RUN-08", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-08 cross:project.scheduled_for_deletion a run in a project scheduled for deletion cannot be retried",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    %{run: run, step: step, work_order: work_order} = failed_run(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, "#{@prefix}/runs/#{run.id}/retries", %{
        "step_id" => step.id
      })

    assert conn.status in [403, 404, 409],
           "expected a refusal, got #{conn.status}: #{conn.resp_body}"

    assert Jason.decode!(conn.resp_body)["code"] in [
             "forbidden",
             "not_found",
             "scheduled_for_deletion"
           ]

    assert run_count(work_order) == 1
  end

  @tag story: "RUN-08", story_line: "cross:auth.missing_grant"
  test "RUN-08 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    %{run: run, step: step, work_order: work_order} = failed_run(project)

    conn =
      assign_bearer(
        conn,
        insert(:project_repo_connection, project: project).access_token
      )

    conn
    |> json_post("#{@prefix}/runs/#{run.id}/retries", %{"step_id" => step.id})
    |> problem(403, "insufficient_scope")

    assert run_count(work_order) == 1
  end
end
