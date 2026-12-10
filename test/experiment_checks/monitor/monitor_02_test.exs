defmodule LightningWeb.ExperimentChecks.Monitor.Monitor02Test do
  @moduledoc """
  Frozen checks for MONITOR-02: a viewer can see a project's runs and errors
  over time.

  The route the spec gives for a project over a chosen period is the project's
  run list, filtered by `inserted_after`/`inserted_before` and `state`, with
  `meta.total_entries` as the count.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_run: 3]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  @failed "failed,crashed,killed,exception,lost"

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project)
    conn = put_req_header(conn, "accept", "application/json")

    %{conn: conn, viewer: viewer, project: project, workflow: workflow}
  end

  defp ago(days), do: DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

  defp iso(days),
    do: days |> ago() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp run_at(workflow, state, days_ago, attrs \\ []) do
    at = ago(days_ago)

    insert_run(
      workflow,
      Keyword.merge([state: state, inserted_at: at], attrs),
      state: wo_state(state),
      last_activity: at
    )
  end

  defp wo_state(:success), do: :success
  defp wo_state(_), do: :failed

  defp list_runs(conn, user, project_id, params) do
    conn
    |> assign_bearer(user)
    |> get("/api/projects/#{project_id}/runs", params)
  end

  defp ids(body), do: body["data"] |> Enum.map(& &1["id"]) |> Enum.sort()

  # Errors over time: within a period, the project's runs, and its failed runs
  # with their error types.
  @tag story: "MONITOR-02", story_line: "story"
  test "MONITOR-02 story a viewer can see a project's runs and errors over time",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    other_workflow = insert(:simple_workflow, project: project)

    ok1 = run_at(workflow, :success, 1)
    ok2 = run_at(other_workflow, :success, 2)
    bad = run_at(workflow, :failed, 3, error_type: "RuntimeError")
    _old = run_at(workflow, :failed, 20, error_type: "RuntimeError")
    _elsewhere = run_at(insert(:simple_workflow), :failed, 1)

    all =
      conn
      |> list_runs(viewer, project.id, %{"inserted_after" => iso(7)})
      |> json_response(200)

    assert ids(all) == Enum.sort([ok1.id, ok2.id, bad.id])
    assert all["meta"]["total_entries"] == 3

    errors =
      conn
      |> list_runs(viewer, project.id, %{
        "inserted_after" => iso(7),
        "state" => @failed
      })
      |> json_response(200)

    assert ids(errors) == [bad.id]
    assert errors["meta"]["total_entries"] == 1

    assert [
             %{
               "attributes" => %{
                 "state" => "failed",
                 "error_type" => "RuntimeError"
               }
             }
           ] =
             errors["data"]
  end

  @tag story: "MONITOR-02", story_line: "req:1"
  test "MONITOR-02 req:1 the period can be changed", %{
    conn: conn,
    viewer: viewer,
    project: project,
    workflow: workflow
  } do
    recent = run_at(workflow, :failed, 2)
    older = run_at(workflow, :failed, 20)
    oldest = run_at(workflow, :failed, 60)

    count = fn params ->
      body =
        conn
        |> list_runs(viewer, project.id, Map.put(params, "state", @failed))
        |> json_response(200)

      {body["meta"]["total_entries"], ids(body)}
    end

    assert count.(%{"inserted_after" => iso(7)}) == {1, [recent.id]}

    assert count.(%{"inserted_after" => iso(30)}) ==
             {2, Enum.sort([recent.id, older.id])}

    assert count.(%{"inserted_after" => iso(90), "inserted_before" => iso(30)}) ==
             {1, [oldest.id]}
  end

  @tag story: "MONITOR-02", story_line: "cross:role.none"
  test "MONITOR-02 cross:role.none a non-collaborator is refused the project's runs",
       %{conn: conn, project: project, workflow: workflow} do
    run_at(workflow, :failed, 1)

    conn
    |> list_runs(insert(:user), project.id, %{"inserted_after" => iso(7)})
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "MONITOR-02", story_line: "cross:auth.mfa_missing"
  test "MONITOR-02 cross:auth.mfa_missing a member without MFA on a project requiring it is refused",
       %{conn: conn} do
    unenrolled = insert(:user, mfa_enabled: false)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: unenrolled, role: :viewer}]
      )

    run_at(insert(:simple_workflow, project: project), :failed, 1)

    conn
    |> list_runs(unenrolled, project.id, %{"inserted_after" => iso(7)})
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "MONITOR-02", story_line: "cross:project.scheduled_for_deletion"
  test "MONITOR-02 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    run_at(workflow, :failed, 1)

    project
    |> Ecto.Changeset.change(
      scheduled_deletion:
        DateTime.utc_now()
        |> DateTime.add(86_400, :second)
        |> DateTime.truncate(:second)
    )
    |> Lightning.Repo.update!()

    conn
    |> list_runs(viewer, project.id, %{"inserted_after" => iso(7)})
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  @tag story: "MONITOR-02", story_line: "cross:auth.missing_grant"
  test "MONITOR-02 cross:auth.missing_grant a token without projects:write is refused",
       %{conn: conn, project: project, workflow: workflow} do
    run_at(workflow, :failed, 1)
    {conn, _account} = with_service_account(conn, ["collections:write"])

    conn
    |> get("/api/projects/#{project.id}/runs", %{"inserted_after" => iso(7)})
    |> assert_refused_for_scope("projects:write")
  end
end
