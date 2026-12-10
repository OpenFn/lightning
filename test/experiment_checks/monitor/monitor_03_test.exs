defmodule LightningWeb.ExperimentChecks.Monitor.Monitor03Test do
  @moduledoc """
  Frozen checks for MONITOR-03: a viewer can see a workflow's run statistics
  over a period on the canvas.

  The route is the workflow health "runs over time" slice, which takes the web
  app's session and `days` (1, 7 or 30).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_run: 3]

  @states ~w(success failed crashed cancelled killed exception lost)

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project)
    conn = put_req_header(conn, "accept", "application/json")

    %{conn: conn, viewer: viewer, project: project, workflow: workflow}
  end

  defp runs(conn, user, project_id, workflow_id, params) do
    conn
    |> log_in_user(user)
    |> get(
      "/api/projects/#{project_id}/workflows/#{workflow_id}/health/runs",
      params
    )
  end

  defp run_at(workflow, state, hours_ago) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600, :second)

    insert_run(workflow, [state: state, inserted_at: at],
      state: if(state == :success, do: :success, else: :failed),
      last_activity: at
    )
  end

  defp total(buckets, state), do: Enum.sum(Enum.map(buckets, & &1[state]))

  @tag story: "MONITOR-03", story_line: "story"
  test "MONITOR-03 story a viewer can see a workflow's run statistics over a period",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    run_at(workflow, :success, 3)
    run_at(workflow, :success, 5 * 24)
    run_at(workflow, :failed, 5 * 24)
    run_at(workflow, :crashed, 20 * 24)
    # Another workflow's run is not counted.
    run_at(insert(:simple_workflow, project: project), :failed, 3)

    expected = [
      {"1", 13, 2, %{"success" => 1, "failed" => 0, "crashed" => 0}},
      {"7", 15, 12, %{"success" => 2, "failed" => 1, "crashed" => 0}},
      {"30", 31, 24, %{"success" => 2, "failed" => 1, "crashed" => 1}}
    ]

    for {days, bucket_count, bucket_hours, totals} <- expected do
      body =
        conn
        |> runs(viewer, project.id, workflow.id, %{"days" => days})
        |> json_response(200)

      assert %{"from" => from, "to" => _} = body["window"]
      assert body["bucket_hours"] == bucket_hours
      assert length(body["buckets"]) == bucket_count, "days=#{days}"
      assert hd(body["buckets"])["at"] == from

      for bucket <- body["buckets"], state <- @states do
        assert is_integer(bucket[state]), "#{state} missing, days=#{days}"
      end

      ats = Enum.map(body["buckets"], & &1["at"])
      assert ats == Enum.sort(ats), "buckets are oldest first"

      for {state, n} <- totals do
        assert total(body["buckets"], state) == n,
               "days=#{days}: #{state} expected #{n}"
      end
    end
  end

  @tag story: "MONITOR-03", story_line: "cross:role.none"
  test "MONITOR-03 cross:role.none a non-collaborator is refused the run statistics",
       %{conn: conn, project: project, workflow: workflow} do
    conn
    |> runs(insert(:user), project.id, workflow.id, %{"days" => "7"})
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "MONITOR-03", story_line: "cross:auth.mfa_missing"
  test "MONITOR-03 cross:auth.mfa_missing a member without MFA on a project requiring it is refused",
       %{conn: conn} do
    unenrolled = insert(:user, mfa_enabled: false)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: unenrolled, role: :viewer}]
      )

    workflow = insert(:simple_workflow, project: project)

    conn
    |> runs(unenrolled, project.id, workflow.id, %{"days" => "7"})
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "MONITOR-03", story_line: "cross:project.scheduled_for_deletion"
  test "MONITOR-03 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion:
        DateTime.utc_now()
        |> DateTime.add(86_400, :second)
        |> DateTime.truncate(:second)
    )
    |> Lightning.Repo.update!()

    conn
    |> runs(viewer, project.id, workflow.id, %{"days" => "7"})
    |> assert_problem(409, :scheduled_for_deletion, [])
  end
end
