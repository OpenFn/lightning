defmodule LightningWeb.API.ProjectHealthControllerTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Workflows.Snapshot

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project)
    other = insert(:simple_workflow, project: project)

    conn = put_req_header(conn, "accept", "application/json")

    %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow,
      other: other
    }
  end

  defp get_project(conn, user, project_id, slice, params \\ %{}) do
    conn
    |> log_in_user(user)
    |> get(~p"/api/projects/#{project_id}/health/#{slice}", params)
  end

  defp get_steps(conn, user, project_id, workflow_id, params \\ %{}) do
    conn
    |> log_in_user(user)
    |> get(
      ~p"/api/projects/#{project_id}/workflows/#{workflow_id}/health/steps",
      params
    )
  end

  defp work_order(workflow, attrs) do
    insert(
      :workorder,
      Keyword.merge(
        [
          workflow: workflow,
          trigger: hd(workflow.triggers),
          dataclip: insert(:dataclip)
        ],
        attrs
      )
    )
  end

  defp run(work_order, attrs) do
    insert(
      :run,
      Keyword.merge(
        [
          work_order: work_order,
          starting_trigger: work_order.trigger,
          dataclip: insert(:dataclip)
        ],
        attrs
      )
    )
  end

  describe "who may reach it" do
    test "a viewer is served every project slice and the steps slice", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow
    } do
      for slice <- ~w(outcomes failures runs) do
        assert %{status: 200} = get_project(conn, viewer, project.id, slice)
      end

      assert %{status: 200} = get_steps(conn, viewer, project.id, workflow.id)
    end

    test "a refused caller gets the same 403 for an existing, unknown and malformed project on every slice, and a superuser 404 or 400",
         %{conn: conn, project: project, workflow: workflow} do
      stranger = insert(:user)
      superuser = insert(:user, role: :superuser)
      short_of_mfa = insert(:user, mfa_enabled: false)

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :owner}]
        )

      unknown = Ecto.UUID.generate()
      refused = {403, :forbidden, []}

      rows =
        for slice <- ~w(outcomes failures runs),
            {caller, project_id, expected} <- [
              {stranger, project.id, refused},
              {stranger, unknown, refused},
              {stranger, "not-a-uuid", refused},
              {short_of_mfa, mfa_project.id, refused},
              {superuser, project.id, refused},
              {superuser, unknown, {404, :not_found, []}},
              {superuser, "not-a-uuid",
               {400, :invalid_parameter,
                [not_a_uuid_entry(%{"path" => "project_id"})]}}
            ] do
          {fn -> get_project(conn, caller, project_id, slice) end, expected}
        end

      steps_rows =
        for {caller, project_id, workflow_id, expected} <- [
              {stranger, project.id, workflow.id, refused},
              {stranger, project.id, unknown, refused},
              {short_of_mfa, mfa_project.id, unknown, refused}
            ] do
          {fn -> get_steps(conn, caller, project_id, workflow_id) end, expected}
        end

      for {request, {status, code, entries}} <- rows ++ steps_rows do
        assert_problem(request.(), status, code, entries)
      end
    end

    test "a project scheduled for deletion is refused on every slice", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow
    } do
      project
      |> Ecto.Changeset.change(scheduled_deletion: ~U[2026-01-01 00:00:00Z])
      |> Lightning.Repo.update!()

      for slice <- ~w(outcomes failures runs) do
        conn
        |> get_project(viewer, project.id, slice)
        |> assert_problem(409, :scheduled_for_deletion, [])
      end

      conn
      |> get_steps(viewer, project.id, workflow.id)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a member reading steps of a workflow in another project, or an unknown one, hears 404",
         %{conn: conn, viewer: viewer, project: project} do
      elsewhere = insert(:simple_workflow)

      for workflow_id <- [elsewhere.id, Ecto.UUID.generate()] do
        conn
        |> get_steps(viewer, project.id, workflow_id)
        |> assert_problem(404, :not_found, [])
      end
    end
  end

  describe "reading a project's outcomes" do
    test "sums finished work orders across the project's workflows, and no other project's",
         %{
           conn: conn,
           viewer: viewer,
           project: project,
           workflow: workflow,
           other: other
         } do
      work_order(workflow, state: :success)
      work_order(workflow, state: :failed)
      work_order(other, state: :success)
      work_order(other, state: :running)
      work_order(insert(:simple_workflow), state: :success)

      body =
        conn
        |> get_project(viewer, project.id, "outcomes")
        |> json_response(200)

      assert %{"success" => 2, "failed" => 1, "crashed" => 0} = body["counts"]
      assert Map.keys(body["window"]) == ["from", "to"]
    end
  end

  describe "reading a project's runs over a period" do
    test "buckets runs from every workflow, and the period can be changed", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow,
      other: other
    } do
      recent = DateTime.add(DateTime.utc_now(), -90, :minute)
      older = DateTime.add(DateTime.utc_now(), -3, :day)

      for {wf, state, at} <- [
            {workflow, :success, recent},
            {other, :failed, recent},
            {other, :crashed, older}
          ] do
        wf
        |> work_order(state: state, last_activity: at)
        |> run(state: state, inserted_at: at)
      end

      sums = fn days ->
        body =
          conn
          |> get_project(viewer, project.id, "runs", %{"days" => days})
          |> json_response(200)

        {body["bucket_hours"], length(body["buckets"]),
         for(
           state <- ~w(success failed crashed),
           do: {state, Enum.sum_by(body["buckets"], & &1[state])}
         )}
      end

      assert sums.("1") ==
               {2, 13, [{"success", 1}, {"failed", 1}, {"crashed", 0}]}

      assert sums.("7") ==
               {12, 15, [{"success", 1}, {"failed", 1}, {"crashed", 1}]}
    end

    test "an unaccepted period is refused", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      conn
      |> get_project(viewer, project.id, "runs", %{"days" => "14"})
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "days",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }
      ])
    end
  end

  describe "reading a project's failures" do
    test "groups failures from every workflow by signature", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow,
      other: other
    } do
      for wf <- [workflow, other] do
        {:ok, snapshot} = Snapshot.create(wf)
        job = hd(wf.jobs)

        wf
        |> work_order(state: :failed)
        |> run(
          state: :failed,
          steps: [
            build(:step,
              job: job,
              snapshot: snapshot,
              input_dataclip: build(:dataclip),
              exit_reason: "fail",
              error_type: "RuntimeError"
            )
          ]
        )
      end

      body =
        conn
        |> get_project(viewer, project.id, "failures")
        |> json_response(200)

      assert body["signatures"]
             |> Enum.map(&{&1["job_id"], &1["count"], &1["error_type"]})
             |> Enum.sort() ==
               Enum.sort([
                 {hd(workflow.jobs).id, 1, "RuntimeError"},
                 {hd(other.jobs).id, 1, "RuntimeError"}
               ])
    end
  end

  describe "reading a workflow's step statistics for the canvas" do
    test "counts finished steps per job by exit reason, with success rate and mean duration",
         %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
      job = hd(workflow.jobs)
      now = DateTime.utc_now()

      step = fn reason, ms ->
        build(:step,
          job: job,
          input_dataclip: build(:dataclip),
          exit_reason: reason,
          started_at: now,
          finished_at: DateTime.add(now, ms, :millisecond)
        )
      end

      workflow
      |> work_order(state: :failed)
      |> run(
        state: :failed,
        steps: [step.("success", 100), step.("success", 300), step.("fail", 200)]
      )

      # Unfinished: not counted.
      workflow
      |> work_order(state: :running)
      |> run(
        state: :started,
        steps: [
          build(:step, job: job, input_dataclip: build(:dataclip))
        ]
      )

      body =
        conn
        |> get_steps(viewer, project.id, workflow.id, %{"days" => "30"})
        |> json_response(200)

      assert DateTime.diff(
               elem(DateTime.from_iso8601(body["window"]["to"]), 1),
               elem(DateTime.from_iso8601(body["window"]["from"]), 1),
               :day
             ) == 30

      assert body["jobs"] == [
               %{
                 "job_id" => job.id,
                 "counts" => %{
                   "success" => 2,
                   "fail" => 1,
                   "crash" => 0,
                   "cancel" => 0,
                   "kill" => 0,
                   "exception" => 0,
                   "lost" => 0
                 },
                 "total" => 3,
                 "success_rate" => 66.67,
                 "mean_duration_ms" => 200
               }
             ]
    end

    test "a workflow with no finished steps lists no jobs", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow
    } do
      body =
        conn
        |> get_steps(viewer, project.id, workflow.id)
        |> json_response(200)

      assert body["jobs"] == []
    end
  end
end
