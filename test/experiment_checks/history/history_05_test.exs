defmodule LightningWeb.ExperimentChecks.History.History05Test do
  @moduledoc """
  HISTORY-05: Editor can cancel many work orders at once.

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
    job = build(:job)

    workflow =
      build(:workflow, project: project)
      |> with_job(job)
      |> with_trigger(trigger)
      |> with_edge({trigger, job})
      |> insert()

    {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)

    %{
      project: project,
      workflow: workflow,
      snapshot: snapshot,
      trigger: Repo.reload!(trigger)
    }
  end

  # A work order with one run in `run_state`; returns {work_order, run}.
  defp work_order_with_run(wf, run_state) do
    input =
      insert(:dataclip,
        project: wf.project,
        type: :http_request,
        body: %{"n" => 1}
      )

    wo_state =
      case run_state do
        :available -> :pending
        :claimed -> :running
        :started -> :running
        other -> other
      end

    %{runs: [run]} =
      work_order =
      insert(:workorder,
        workflow: wf.workflow,
        trigger: wf.trigger,
        dataclip: input,
        snapshot: wf.snapshot,
        state: wo_state,
        runs: [
          %{
            state: run_state,
            dataclip: input,
            starting_trigger: wf.trigger,
            snapshot: wf.snapshot
          }
        ]
      )

    {work_order, run}
  end

  defp cancellations(conn, project, body),
    do:
      post(
        conn,
        "/api/projects/#{project.id}/work_orders/cancellations",
        Jason.encode!(body)
      )

  defp state_of(run), do: Repo.reload!(run).state

  setup %{conn: conn} do
    project = insert(:project)
    {editor, _} = member(conn, project, :editor)
    %{conn: conn, project: project, editor: editor, wf: workflow_in(project)}
  end

  @tag story: "HISTORY-05", story_line: "story"
  test "HISTORY-05 story an editor cancels many work orders at once",
       %{editor: editor, project: project, wf: wf} do
    {a, run_a} = work_order_with_run(wf, :available)
    {b, run_b} = work_order_with_run(wf, :available)
    {c, run_c} = work_order_with_run(wf, :available)

    conn =
      cancellations(editor, project, %{"work_order_ids" => [a.id, b.id, c.id]})

    assert json_response(conn, 202) == %{"cancelled" => 3}

    for run <- [run_a, run_b, run_c] do
      assert state_of(run) == :cancelled
    end
  end

  @tag story: "HISTORY-05", story_line: "req:1"
  test "HISTORY-05 req:1 only runs not yet started are cancelled",
       %{editor: editor, project: project, wf: wf} do
    {waiting, waiting_run} = work_order_with_run(wf, :available)
    {claimed, claimed_run} = work_order_with_run(wf, :claimed)
    {started, started_run} = work_order_with_run(wf, :started)
    {done, done_run} = work_order_with_run(wf, :success)

    conn =
      cancellations(editor, project, %{
        "work_order_ids" => [waiting.id, claimed.id, started.id, done.id]
      })

    assert json_response(conn, 202) == %{"cancelled" => 1}

    assert state_of(waiting_run) == :cancelled
    assert state_of(claimed_run) == :claimed
    assert state_of(started_run) == :started
    assert state_of(done_run) == :success
  end

  @tag story: "HISTORY-05", story_line: "cross:role.none"
  test "HISTORY-05 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project, wf: wf} do
    {wo, run} = work_order_with_run(wf, :available)
    stranger = assign_bearer(api(conn), insert(:user))

    stranger
    |> cancellations(project, %{"work_order_ids" => [wo.id]})
    |> assert_problem(403, :forbidden)

    assert state_of(run) == :available
  end

  @tag story: "HISTORY-05", story_line: "cross:auth.mfa_missing"
  test "HISTORY-05 cross:auth.mfa_missing an editor without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    {editor, _} = member(conn, guarded, :editor)
    {wo, run} = work_order_with_run(workflow_in(guarded), :available)

    editor
    |> cancellations(guarded, %{"work_order_ids" => [wo.id]})
    |> assert_problem(403, :forbidden)

    assert state_of(run) == :available
  end

  @tag story: "HISTORY-05", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-05 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    {editor, _} = member(conn, doomed, :editor)
    {wo, run} = work_order_with_run(workflow_in(doomed), :available)

    editor
    |> cancellations(doomed, %{"work_order_ids" => [wo.id]})
    |> assert_problem(409, :scheduled_for_deletion)

    assert state_of(run) == :available
  end

  @tag story: "HISTORY-05", story_line: "cross:auth.missing_grant"
  test "HISTORY-05 cross:auth.missing_grant a token without the needed grant is refused",
       %{conn: conn, project: project, wf: wf} do
    {wo, run} = work_order_with_run(wf, :available)

    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    conn = cancellations(token_conn, project, %{"work_order_ids" => [wo.id]})
    assert conn.status == 403

    assert Jason.decode!(conn.resp_body)["code"] in [
             "insufficient_scope",
             "forbidden"
           ]

    assert state_of(run) == :available
  end
end
