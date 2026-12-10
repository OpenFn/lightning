defmodule LightningWeb.ExperimentChecks.Run.Run01Test do
  @moduledoc """
  Frozen checks for RUN-01: an editor can run a workflow manually.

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

  @tag story: "RUN-01", story_line: "story"
  test "RUN-01 story an editor runs a workflow by hand and gets a work order with a run",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, route(project, workflow), %{
        "trigger_id" => trigger.id,
        "body" => %{"patient" => "a"}
      })

    assert %{"data" => %{"type" => "work_orders", "id" => id}} =
             json_response(conn, 201)

    assert get_resp_header(conn, "x-meta-work-order-id") == [id]
    assert [_run_id] = get_resp_header(conn, "x-meta-run-id")

    work_order = Repo.get!(WorkOrder, id)
    assert work_order.workflow_id == workflow.id

    run = run_for_response(conn)
    assert run.work_order_id == id
  end

  @tag story: "RUN-01", story_line: "req:1"
  test "RUN-01 req:1 input can be empty, custom, or an existing dataclip",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = workflow_in(project)
    conn = member(conn, project, :editor)

    empty =
      json_post(conn, route(project, workflow), %{"trigger_id" => trigger.id})

    assert json_response(empty, 201)
    assert_input(run_for_response(empty), %{})

    custom =
      json_post(conn, route(project, workflow), %{
        "trigger_id" => trigger.id,
        "body" => %{"custom" => 42}
      })

    assert json_response(custom, 201)
    assert_input(run_for_response(custom), %{"custom" => 42})

    existing =
      insert(:dataclip,
        project: project,
        type: :saved_input,
        body: %{"saved" => true}
      )

    reused =
      json_post(conn, route(project, workflow), %{
        "trigger_id" => trigger.id,
        "dataclip_id" => existing.id
      })

    assert json_response(reused, 201)
    assert run_for_response(reused).dataclip_id == existing.id
  end

  @tag story: "RUN-01", story_line: "cross:role.none"
  test "RUN-01 cross:role.none a caller who is not a collaborator is refused 403 and nothing runs",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = workflow_in(project)
    conn = assign_bearer(conn, insert(:user))

    conn =
      json_post(conn, route(project, workflow), %{"trigger_id" => trigger.id})

    problem(conn, 403, "forbidden")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-01", story_line: "cross:auth.mfa_missing"
  test "RUN-01 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    %{workflow: workflow, trigger: trigger} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, route(project, workflow), %{"trigger_id" => trigger.id})

    problem(conn, 403, "forbidden")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-01", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-01 cross:project.scheduled_for_deletion a project scheduled for deletion is refused 409 and nothing runs",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    %{workflow: workflow, trigger: trigger} = workflow_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_post(conn, route(project, workflow), %{"trigger_id" => trigger.id})

    problem(conn, 409, "scheduled_for_deletion")
    assert work_order_count(workflow) == 0
  end

  @tag story: "RUN-01", story_line: "cross:auth.missing_grant"
  test "RUN-01 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = workflow_in(project)

    conn =
      assign_bearer(
        conn,
        insert(:project_repo_connection, project: project).access_token
      )

    conn =
      json_post(conn, route(project, workflow), %{"trigger_id" => trigger.id})

    problem(conn, 403, "insufficient_scope")
    assert work_order_count(workflow) == 0
  end
end
