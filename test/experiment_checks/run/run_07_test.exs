defmodule LightningWeb.ExperimentChecks.Run.Run07Test do
  @moduledoc """
  Frozen checks for RUN-07: an editor can cancel a run that is still queued.

  Route: `PATCH /api/runs/:id` with `{"state": "cancelled"}`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]

  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.Workflows.Snapshot

  @prefix "/api"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp json_patch(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> patch(path, Jason.encode!(body))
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

  defp queued_run(project) do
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
    [trigger] = workflow.triggers
    input = insert(:dataclip, project: project, body: %{"queued" => true})

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: input,
        snapshot: snapshot
      )

    insert(:run,
      work_order: work_order,
      dataclip: input,
      starting_trigger: trigger,
      snapshot: snapshot,
      state: :available
    )
  end

  defp state_of(run), do: Repo.get!(Run, run.id).state

  @tag story: "RUN-07", story_line: "story"
  test "RUN-07 story an editor cancels a run that is still queued",
       %{conn: conn} do
    project = insert(:project)
    run = queued_run(project)
    conn = member(conn, project, :editor)

    conn =
      json_patch(conn, "#{@prefix}/runs/#{run.id}", %{"state" => "cancelled"})

    assert %{
             "data" => %{
               "type" => "runs",
               "id" => id,
               "attributes" => %{"state" => "cancelled"}
             }
           } = json_response(conn, 200)

    assert id == run.id
    assert state_of(run) == :cancelled
  end

  @tag story: "RUN-07", story_line: "cross:role.none"
  test "RUN-07 cross:role.none a caller who is not a collaborator is refused 403 and the run stays queued",
       %{conn: conn} do
    project = insert(:project)
    run = queued_run(project)
    conn = assign_bearer(conn, insert(:user))

    conn
    |> json_patch("#{@prefix}/runs/#{run.id}", %{"state" => "cancelled"})
    |> problem(403, "forbidden")

    assert state_of(run) == :available
  end

  @tag story: "RUN-07", story_line: "cross:auth.mfa_missing"
  test "RUN-07 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    run = queued_run(project)
    conn = member(conn, project, :editor)

    conn
    |> json_patch("#{@prefix}/runs/#{run.id}", %{"state" => "cancelled"})
    |> problem(403, "forbidden")

    assert state_of(run) == :available
  end

  @tag story: "RUN-07", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-07 cross:project.scheduled_for_deletion a run in a project scheduled for deletion cannot be cancelled",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    run = queued_run(project)
    conn = member(conn, project, :editor)

    conn =
      json_patch(conn, "#{@prefix}/runs/#{run.id}", %{"state" => "cancelled"})

    assert conn.status in [403, 404, 409],
           "expected a refusal, got #{conn.status}: #{conn.resp_body}"

    assert Jason.decode!(conn.resp_body)["code"] in [
             "forbidden",
             "not_found",
             "scheduled_for_deletion"
           ]

    assert state_of(run) == :available
  end

  @tag story: "RUN-07", story_line: "cross:auth.missing_grant"
  test "RUN-07 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    run = queued_run(project)

    conn =
      assign_bearer(
        conn,
        insert(:project_repo_connection, project: project).access_token
      )

    conn
    |> json_patch("#{@prefix}/runs/#{run.id}", %{"state" => "cancelled"})
    |> problem(403, "insufficient_scope")

    assert state_of(run) == :available
  end
end
