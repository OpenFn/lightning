defmodule LightningWeb.ExperimentChecks.Run.Run03Test do
  @moduledoc """
  Frozen checks for RUN-03: a webhook caller can start a workflow by sending a
  request.

  Route: `POST /i/:trigger_id`. Not async: one check lowers the instance's
  body size limit, which is application config.
  """
  use LightningWeb.ConnCase, async: false

  import Ecto.Query
  import Lightning.Factories

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.WorkOrder

  setup [:stub_rate_limiter_ok, :stub_usage_limiter_ok]

  setup %{conn: conn} do
    Mox.stub(Lightning.MockConfig, :cors_origin, fn -> "*" end)
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp json_post(conn, path, body) when is_binary(body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, body)
  end

  defp json_post(conn, path, body),
    do: json_post(conn, path, Jason.encode!(body))

  defp webhook_workflow(project, trigger_attrs \\ []) do
    trigger =
      build(
        :trigger,
        Keyword.merge([type: :webhook, enabled: true], trigger_attrs)
      )

    job = build(:job)

    workflow =
      build(:workflow, project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job})
      |> insert()
      |> with_snapshot()

    %{workflow: workflow, trigger: hd(workflow.triggers)}
  end

  defp counts(workflow) do
    work_orders =
      Repo.aggregate(
        from(w in WorkOrder, where: w.workflow_id == ^workflow.id),
        :count
      )

    runs =
      Repo.aggregate(
        from(r in Run,
          join: w in WorkOrder,
          on: w.id == r.work_order_id,
          where: w.workflow_id == ^workflow.id
        ),
        :count
      )

    %{work_orders: work_orders, runs: runs}
  end

  defp problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["code"] == code
    body
  end

  defp attach_api_key(trigger, project, key) do
    method =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :api,
        api_key: key
      )

    trigger
    |> Repo.preload(:webhook_auth_methods)
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_assoc(:webhook_auth_methods, [method])
    |> Repo.update!()
  end

  @tag story: "RUN-03", story_line: "story"
  test "RUN-03 story a webhook caller starts a workflow by sending a request",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = webhook_workflow(project)

    conn = json_post(conn, "/i/#{trigger.id}", %{"patient" => "p-1"})

    assert %{"work_order_id" => work_order_id} = json_response(conn, 200)
    assert get_resp_header(conn, "x-meta-work-order-id") == [work_order_id]

    assert %WorkOrder{workflow_id: workflow_id} =
             Repo.get!(WorkOrder, work_order_id)

    assert workflow_id == workflow.id
  end

  @tag story: "RUN-03", story_line: "req:1"
  test "RUN-03 req:1 creates a work order and a run with the request body as input",
       %{conn: conn} do
    project = insert(:project)
    %{trigger: trigger} = webhook_workflow(project)
    sent = %{"patient" => "p-2", "visits" => [1, 2]}

    conn = json_post(conn, "/i/#{trigger.id}", sent)

    assert %{"work_order_id" => work_order_id} = json_response(conn, 200)

    assert [run] =
             Repo.all(from(r in Run, where: r.work_order_id == ^work_order_id))

    assert get_resp_header(conn, "x-meta-run-id") == [run.id]

    body =
      Repo.one!(
        from(d in Dataclip, where: d.id == ^run.dataclip_id, select: d.body)
      )

    assert body == sent or (is_map(body) and body["data"] == sent),
           "run input was #{inspect(body)}"
  end

  @tag story: "RUN-03", story_line: "req:2"
  test "RUN-03 req:2 a refused request (a JSON body that does not parse) creates no run",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = webhook_workflow(project)

    conn = json_post(conn, "/i/#{trigger.id}", ~s({"patient": ))

    problem(conn, 400, "malformed")
    assert counts(workflow) == %{work_orders: 0, runs: 0}
  end

  @tag story: "RUN-03", story_line: "req:3"
  test "RUN-03 req:3 a request body over the instance's size limit is refused 413 and creates no work order",
       %{conn: conn} do
    previous = Application.get_env(:lightning, :max_dataclip_size_bytes)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:lightning, :max_dataclip_size_bytes, previous),
        else: Application.delete_env(:lightning, :max_dataclip_size_bytes)
    end)

    Application.put_env(:lightning, :max_dataclip_size_bytes, 1_000)

    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = webhook_workflow(project)

    conn =
      json_post(conn, "/i/#{trigger.id}", %{
        "data" => String.duplicate("a", 5_000)
      })

    problem(conn, 413, "content_too_large")
    assert counts(workflow) == %{work_orders: 0, runs: 0}
  end

  @tag story: "RUN-03", story_line: "scen:trigger.disabled"
  test "RUN-03 scen:trigger.disabled a disabled trigger refuses 403 trigger_disabled and creates no work order",
       %{conn: conn} do
    project = insert(:project)

    %{workflow: workflow, trigger: trigger} =
      webhook_workflow(project, enabled: false)

    conn = json_post(conn, "/i/#{trigger.id}", %{"patient" => "p-3"})

    problem(conn, 403, "trigger_disabled")
    assert counts(workflow) == %{work_orders: 0, runs: 0}
  end

  @tag story: "RUN-03", story_line: "scen:webhook.auth_failed"
  test "RUN-03 scen:webhook.auth_failed wrong webhook credentials are refused and create no work order",
       %{conn: conn} do
    project = insert(:project)
    %{workflow: workflow, trigger: trigger} = webhook_workflow(project)
    attach_api_key(trigger, project, "the-right-key")

    conn =
      conn
      |> put_req_header("x-api-key", "the-wrong-key")
      |> json_post("/i/#{trigger.id}", %{"patient" => "p-4"})

    problem(conn, 404, "not_found")
    assert counts(workflow) == %{work_orders: 0, runs: 0}
  end

  @tag story: "RUN-03", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-03 cross:project.scheduled_for_deletion a webhook in a project scheduled for deletion is not found and creates no work order",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    %{workflow: workflow, trigger: trigger} = webhook_workflow(project)

    conn = json_post(conn, "/i/#{trigger.id}", %{"patient" => "p-5"})

    problem(conn, 404, "not_found")
    assert counts(workflow) == %{work_orders: 0, runs: 0}
  end
end
