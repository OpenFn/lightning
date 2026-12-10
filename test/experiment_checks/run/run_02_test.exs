defmodule LightningWeb.ExperimentChecks.Run.Run02Test do
  @moduledoc """
  Frozen checks for RUN-02: an editor can run a workflow from a chosen step.

  Route: `POST /api/projects/:project_id/workflows/:workflow_id/work_orders`.
  Black box: HTTP in, status/body/headers and base-commit tables out.
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.WorkOrder

  @prefix "/api"

  setup [:stub_rate_limiter_ok, :stub_usage_limiter_ok]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp route(project, workflow),
    do: "#{@prefix}/projects/#{project.id}/workflows/#{workflow.id}/work_orders"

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

  defp workflow_in(project) do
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

    %{
      workflow: workflow,
      trigger: hd(workflow.triggers),
      job_a: Enum.find(workflow.jobs, &(&1.name == "first")),
      job_b: Enum.find(workflow.jobs, &(&1.name == "second"))
    }
  end

  defp work_order_count(workflow) do
    Repo.aggregate(
      from(w in WorkOrder, where: w.workflow_id == ^workflow.id),
      :count
    )
  end

  defp problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["code"] == code
    body
  end

  defp run_for_response(conn) do
    [run_id] = get_resp_header(conn, "x-meta-run-id")
    Repo.get!(Run, run_id)
  end

  defp input_body(%Dataclip{id: id}) do
    Repo.one!(from(d in Dataclip, where: d.id == ^id, select: d.body))
  end

  # A manual input may be stored as sent, or wrapped under "data".
  defp assert_input(run, expected) do
    body = input_body(%Dataclip{id: run.dataclip_id})

    assert body == expected or (is_map(body) and body["data"] == expected),
           "run input was #{inspect(body)}, expected #{inspect(expected)}"
  end

  @tag story: "RUN-02", story_line: "story"
  test "RUN-02 story an editor runs a workflow from a chosen step and the run starts at that step",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, job_b: job_b} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, route(project, workflow), %{
        "job_id" => job_b.id,
        "body" => %{"from" => "second"}
      })

    assert %{"data" => %{"type" => "work_orders", "id" => id}} =
             json_response(conn, 201)

    assert get_resp_header(conn, "x-meta-work-order-id") == [id]

    run = run_for_response(conn)
    assert run.work_order_id == id
    assert run.starting_job_id == job_b.id
  end

  @tag story: "RUN-02", story_line: "req:1"
  test "RUN-02 req:1 input can be chosen as for a manual run: empty, custom, or an existing dataclip",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, job_b: job_b} = workflow_in(project)
    conn = member(conn, project, :editor)

    empty = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})
    assert json_response(empty, 201)
    assert_input(run_for_response(empty), %{})

    custom =
      json_post(conn, route(project, workflow), %{
        "job_id" => job_b.id,
        "body" => %{"custom" => 7}
      })

    assert json_response(custom, 201)
    assert_input(run_for_response(custom), %{"custom" => 7})

    existing =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"earlier" => "output"}
      )

    reused =
      json_post(conn, route(project, workflow), %{
        "job_id" => job_b.id,
        "dataclip_id" => existing.id
      })

    assert json_response(reused, 201)
    run = run_for_response(reused)
    assert run.dataclip_id == existing.id
    assert run.starting_job_id == job_b.id
  end

  @tag story: "RUN-02", story_line: "req:2"
  test "RUN-02 req:2 earlier steps do not run: the run starts at the chosen job, not the trigger",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, job_a: job_a, job_b: job_b} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})
    assert json_response(conn, 201)

    run = run_for_response(conn)
    assert run.starting_job_id == job_b.id
    assert run.starting_job_id != job_a.id
    assert is_nil(run.starting_trigger_id)

    steps_for_first =
      Repo.aggregate(
        from(rs in Lightning.RunStep,
          join: s in Lightning.Invocation.Step,
          on: s.id == rs.step_id,
          where: rs.run_id == ^run.id and s.job_id == ^job_a.id
        ),
        :count
      )

    assert steps_for_first == 0
  end

  @tag story: "RUN-02", story_line: "cross:role.none"
  test "RUN-02 cross:role.none a caller who is not a collaborator is refused 403 and nothing runs",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, job_b: job_b} = workflow_in(project)
    conn = assign_bearer(conn, insert(:user))

    conn = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})

    problem(conn, 403, "forbidden")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-02", story_line: "cross:auth.mfa_missing"
  test "RUN-02 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    %{workflow: workflow, job_b: job_b} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})

    problem(conn, 403, "forbidden")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-02", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-02 cross:project.scheduled_for_deletion a project scheduled for deletion is refused 409 and nothing runs",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    %{workflow: workflow, job_b: job_b} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})

    problem(conn, 409, "scheduled_for_deletion")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-02", story_line: "cross:auth.missing_grant"
  test "RUN-02 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, job_b: job_b} = workflow_in(project)

    conn =
      assign_bearer(
        conn,
        insert(:project_repo_connection, project: project).access_token
      )

    conn = json_post(conn, route(project, workflow), %{"job_id" => job_b.id})

    problem(conn, 403, "insufficient_scope")
    assert work_order_count(workflow) == 0
  end
end
