defmodule LightningWeb.ExperimentChecks.History.History04Test do
  @moduledoc """
  HISTORY-04: Editor can retry many work orders at once.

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

  defp workflow_in(project) do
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

    {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)

    %{
      workflow: workflow,
      snapshot: snapshot,
      trigger: Repo.reload!(trigger),
      jobs: Repo.reload!([job_a, job_b])
    }
  end

  # A failed work order whose one run went through job_a and failed on job_b.
  defp failed_work_order(%{project: project} = wf, opts \\ []) do
    %{
      workflow: workflow,
      snapshot: snapshot,
      trigger: trigger,
      jobs: [job_a, job_b]
    } =
      wf

    wiped? = Keyword.get(opts, :wiped, false)

    input =
      if wiped? do
        insert(:dataclip,
          project: project,
          type: :http_request,
          body: nil,
          wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )
      else
        insert(:dataclip,
          project: project,
          type: :http_request,
          body: %{"n" => 1}
        )
      end

    middle =
      if wiped? do
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: nil,
          wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )
      else
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: %{"n" => 2}
        )
      end

    now = DateTime.utc_now()

    step_a =
      insert(:step,
        job: job_a,
        snapshot: snapshot,
        input_dataclip: input,
        output_dataclip: middle,
        exit_reason: "success",
        started_at: now,
        finished_at: DateTime.add(now, 1, :second)
      )

    step_b =
      insert(:step,
        job: job_b,
        snapshot: snapshot,
        input_dataclip: middle,
        exit_reason: "fail",
        started_at: DateTime.add(now, 2, :second),
        finished_at: DateTime.add(now, 3, :second)
      )

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: input,
        snapshot: snapshot,
        state: :failed,
        runs: [
          %{
            state: :failed,
            dataclip: input,
            starting_trigger: trigger,
            snapshot: snapshot,
            steps: [step_a, step_b]
          }
        ]
      )

    work_order
  end

  defp retries(conn, project, body),
    do:
      post(
        conn,
        "/api/projects/#{project.id}/work_orders/retries",
        Jason.encode!(body)
      )

  defp run_count(work_order) do
    import Ecto.Query

    Repo.aggregate(
      from(r in Lightning.Run, where: r.work_order_id == ^work_order.id),
      :count
    )
  end

  setup %{conn: conn} do
    project = insert(:project)
    {editor, user} = member(conn, project, :editor)
    wf = workflow_in(project) |> Map.put(:project, project)
    %{conn: conn, project: project, editor: editor, user: user, wf: wf}
  end

  @tag story: "HISTORY-04", story_line: "story"
  test "HISTORY-04 story an editor retries many work orders at once",
       %{editor: editor, project: project, wf: wf} do
    a = failed_work_order(wf)
    b = failed_work_order(wf)
    c = failed_work_order(wf)

    conn = retries(editor, project, %{"work_order_ids" => [a.id, b.id, c.id]})

    assert json_response(conn, 202) == %{"enqueued" => 3, "discarded" => 0}
  end

  @tag story: "HISTORY-04", story_line: "req:1"
  test "HISTORY-04 req:1 retries from the start or from a chosen step",
       %{editor: editor, project: project, wf: wf} do
    %{jobs: [_job_a, job_b]} = wf

    # From the start, chosen by filter.
    from_start = failed_work_order(wf)

    conn =
      retries(editor, project, %{
        "filter" => %{"id" => from_start.id}
      })

    assert json_response(conn, 202) == %{"enqueued" => 1, "discarded" => 0}

    # From a chosen job.
    from_job = failed_work_order(wf)

    conn =
      retries(editor, project, %{
        "work_order_ids" => [from_job.id],
        "job_id" => job_b.id
      })

    assert json_response(conn, 202) == %{"enqueued" => 1, "discarded" => 0}

    assert Repo.get_by(Lightning.Run,
             work_order_id: from_job.id,
             starting_job_id: job_b.id
           ),
           "expected a new run starting from the chosen job"
  end

  @tag story: "HISTORY-04", story_line: "req:2"
  test "HISTORY-04 req:2 work orders whose input was erased are skipped and reported",
       %{editor: editor, project: project, wf: wf} do
    kept = failed_work_order(wf)
    erased = failed_work_order(wf, wiped: true)
    before = run_count(erased)

    conn = retries(editor, project, %{"work_order_ids" => [kept.id, erased.id]})

    assert json_response(conn, 202) == %{"enqueued" => 1, "discarded" => 1}
    assert run_count(erased) == before
  end

  @tag story: "HISTORY-04", story_line: "scen:project.zero_persistence"
  test "HISTORY-04 scen:project.zero_persistence all are skipped",
       %{conn: conn} do
    project = insert(:project, retention_policy: :erase_all)
    {editor, _} = member(conn, project, :editor)
    wf = workflow_in(project) |> Map.put(:project, project)

    a = failed_work_order(wf, wiped: true)
    b = failed_work_order(wf, wiped: true)

    conn = retries(editor, project, %{"work_order_ids" => [a.id, b.id]})

    assert json_response(conn, 202) == %{"enqueued" => 0, "discarded" => 2}
    assert run_count(a) == 1
    assert run_count(b) == 1
  end

  @tag story: "HISTORY-04", story_line: "cross:role.none"
  test "HISTORY-04 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project, wf: wf} do
    wo = failed_work_order(wf)
    stranger = assign_bearer(api(conn), insert(:user))

    stranger
    |> retries(project, %{"work_order_ids" => [wo.id]})
    |> assert_problem(403, :forbidden)

    assert run_count(wo) == 1
  end

  @tag story: "HISTORY-04", story_line: "cross:auth.mfa_missing"
  test "HISTORY-04 cross:auth.mfa_missing an editor without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    {editor, _} = member(conn, guarded, :editor)
    wf = workflow_in(guarded) |> Map.put(:project, guarded)
    wo = failed_work_order(wf)

    editor
    |> retries(guarded, %{"work_order_ids" => [wo.id]})
    |> assert_problem(403, :forbidden)

    assert run_count(wo) == 1
  end

  @tag story: "HISTORY-04", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-04 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    {editor, _} = member(conn, doomed, :editor)
    wf = workflow_in(doomed) |> Map.put(:project, doomed)
    wo = failed_work_order(wf)

    editor
    |> retries(doomed, %{"work_order_ids" => [wo.id]})
    |> assert_problem(409, :scheduled_for_deletion)

    assert run_count(wo) == 1
  end

  @tag story: "HISTORY-04", story_line: "cross:auth.missing_grant"
  test "HISTORY-04 cross:auth.missing_grant a token without the needed grant is refused",
       %{conn: conn, project: project, wf: wf} do
    wo = failed_work_order(wf)

    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    conn = retries(token_conn, project, %{"work_order_ids" => [wo.id]})
    assert conn.status == 403

    assert Jason.decode!(conn.resp_body)["code"] in [
             "insufficient_scope",
             "forbidden"
           ]

    assert run_count(wo) == 1
  end
end
