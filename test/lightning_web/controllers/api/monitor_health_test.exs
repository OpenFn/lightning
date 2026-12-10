defmodule LightningWeb.API.MonitorHealthTest do
  @moduledoc """
  MONITOR-01..03: a viewer sees a workflow's health, the project's summary on
  the workflow list, the project's runs and errors over a period they choose,
  and a workflow's per-job step stats for the canvas. Over the web app's
  session and over `/api/v3` with a token.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:simple_workflow, project: project, name: "A flow")
    other = insert(:simple_workflow, project: project, name: "B flow")

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      viewer: viewer,
      project: project,
      workflow: workflow,
      other: other
    }
  end

  defp with_token(conn, user) do
    put_req_header(
      conn,
      "authorization",
      "Bearer #{Lightning.Accounts.generate_api_token(user)}"
    )
  end

  defp failed_work_order(workflow, opts \\ []) do
    trigger = hd(workflow.triggers)
    job = hd(workflow.jobs)
    at = Keyword.get(opts, :at, DateTime.add(DateTime.utc_now(), -90, :minute))
    state = Keyword.get(opts, :state, :failed)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: insert(:dataclip),
        state: state,
        last_activity: at
      )

    snapshot =
      case Lightning.Workflows.Snapshot.get_all_for(workflow) do
        [snapshot | _] ->
          snapshot

        [] ->
          {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)
          snapshot
      end

    exit_reason = if state == :success, do: "success", else: "fail"

    insert(:run,
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: insert(:dataclip),
      state: state,
      inserted_at: at,
      steps: [
        build(:step,
          job: job,
          snapshot: snapshot,
          input_dataclip: build(:dataclip),
          exit_reason: exit_reason,
          error_type: if(state == :success, do: nil, else: "RuntimeError"),
          started_at: at,
          finished_at: DateTime.add(at, 2, :second),
          inserted_at: at
        )
      ]
    )

    work_order
  end

  describe "MONITOR-01 a workflow's health" do
    test "a viewer reads outcomes and failures with the session and with a token",
         %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
      failed_work_order(workflow)

      for {conn, prefix} <- [
            {log_in_user(conn, viewer), "/api"},
            {with_token(conn, viewer), "/api/v3"}
          ] do
        base =
          "#{prefix}/projects/#{project.id}/workflows/#{workflow.id}/health"

        assert %{"counts" => %{"failed" => 1, "success" => 0}} =
                 conn |> get(base <> "/outcomes") |> json_response(200)

        assert %{
                 "signatures" => [
                   %{"count" => 1, "error_type" => "RuntimeError"}
                 ]
               } =
                 conn |> get(base <> "/failures") |> json_response(200)
      end
    end

    test "the workflow list's summary: each workflow and the project's totals",
         %{
           conn: conn,
           viewer: viewer,
           project: project,
           workflow: workflow,
           other: other
         } do
      failed_work_order(workflow)
      failed_work_order(other, state: :success)
      failed_work_order(other, state: :success)

      body =
        conn
        |> with_token(viewer)
        |> get("/api/v3/projects/#{project.id}/health/workflows")
        |> json_response(200)

      assert %{"from" => _, "to" => _} = body["window"]

      assert [
               %{
                 "workflow_id" => first_id,
                 "name" => "A flow",
                 "work_orders" => %{"failed" => 1, "success" => 0},
                 "work_orders_count" => 1,
                 "failed_work_orders_count" => 1,
                 "runs" => %{"failed" => 1},
                 "last_work_order" => %{"state" => "failed"},
                 "last_failed_work_order" => %{"state" => "failed"}
               },
               %{
                 "workflow_id" => second_id,
                 "work_orders" => %{"success" => 2, "failed" => 0},
                 "work_orders_count" => 2,
                 "step_count" => 2,
                 "step_success_rate" => 100.0
               }
             ] = body["workflows"]

      assert {first_id, second_id} == {workflow.id, other.id}

      assert %{
               "work_orders" => %{"total" => 3, "failed" => 1, "success" => 2},
               "runs" => %{"total" => 3, "failed" => 1, "success" => 2}
             } = body["project"]
    end

    test "deleted workflows are left out of the list", %{
      conn: conn,
      viewer: viewer,
      project: project,
      other: other
    } do
      other
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Lightning.Repo.update!()

      assert %{"workflows" => [%{"name" => "A flow"}]} =
               conn
               |> log_in_user(viewer)
               |> get("/api/projects/#{project.id}/health/workflows")
               |> json_response(200)
    end
  end

  describe "MONITOR-02 a project's runs and errors over time" do
    test "runs from every workflow, bucketed; the period can be changed", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow,
      other: other
    } do
      failed_work_order(workflow)
      failed_work_order(other, state: :success)

      failed_work_order(other,
        at: DateTime.add(DateTime.utc_now(), -10, :day)
      )

      conn = with_token(conn, viewer)

      for {days, buckets, hours, failed} <- [
            {"1", 13, 2, 1},
            {"7", 15, 12, 1},
            {"30", 31, 24, 2}
          ] do
        body =
          conn
          |> get("/api/v3/projects/#{project.id}/health/runs", %{"days" => days})
          |> json_response(200)

        assert length(body["buckets"]) == buckets
        assert body["bucket_hours"] == hours
        assert Enum.sum_by(body["buckets"], & &1["failed"]) == failed
        assert Enum.sum_by(body["buckets"], & &1["success"]) == 1
      end
    end

    test "defaults to 7 days, and cuts buckets on the x-timezone clock", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      response =
        conn
        |> log_in_user(viewer)
        |> put_req_header("x-timezone", "Africa/Nairobi")
        |> get("/api/projects/#{project.id}/health/runs")

      assert %{"timezone" => "Africa/Nairobi", "bucket_hours" => 12} =
               json_response(response, 200)

      assert get_resp_header(response, "vary") == ["x-timezone"]
    end

    test "outcomes and failures across workflows, each failure naming its workflow",
         %{
           conn: conn,
           viewer: viewer,
           project: project,
           workflow: workflow,
           other: other
         } do
      failed_work_order(workflow)
      failed_work_order(other)
      failed_work_order(other, state: :success)
      failed_work_order(insert(:simple_workflow))

      conn = with_token(conn, viewer)

      assert %{"counts" => %{"failed" => 2, "success" => 1, "crashed" => 0}} =
               conn
               |> get("/api/v3/projects/#{project.id}/health/outcomes")
               |> json_response(200)

      %{"signatures" => signatures} =
        conn
        |> get("/api/v3/projects/#{project.id}/health/failures", %{
          "days" => "30"
        })
        |> json_response(200)

      assert signatures |> Enum.map(& &1["workflow_id"]) |> Enum.sort() ==
               Enum.sort([workflow.id, other.id])

      assert Enum.all?(signatures, &(&1["count"] == 1))
    end

    test "a period other than 1, 7 or 30 is refused", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      for path <- ~w(runs outcomes failures) do
        conn
        |> with_token(viewer)
        |> get("/api/v3/projects/#{project.id}/health/#{path}", %{
          "days" => "14"
        })
        |> assert_problem(400, :invalid_parameter, [
          %{
            "parameter" => "days",
            "code" => "not_allowed",
            "detail" => "is invalid"
          }
        ])
      end
    end
  end

  describe "MONITOR-03 a workflow's run statistics on the canvas" do
    test "finished steps per job, with counts by exit reason and mean duration",
         %{conn: conn, viewer: viewer, project: project} do
      workflow = insert(:complex_workflow, project: project)
      failed_work_order(workflow)
      failed_work_order(workflow, state: :success)
      failed_work_order(workflow, state: :success)

      body =
        conn
        |> with_token(viewer)
        |> get(
          "/api/v3/projects/#{project.id}/workflows/#{workflow.id}/health/steps",
          %{"days" => "30"}
        )
        |> json_response(200)

      job = hd(workflow.jobs)
      assert length(body["jobs"]) == length(workflow.jobs)

      assert [
               %{
                 "job_id" => job_id,
                 "total" => 3,
                 "counts" => %{"success" => 2, "fail" => 1, "crash" => 0},
                 "mean_duration_ms" => 2000
               }
               | idle
             ] = body["jobs"]

      assert job_id == job.id

      assert Enum.all?(
               idle,
               &(&1["total"] == 0 and is_nil(&1["mean_duration_ms"]))
             )
    end

    test "steps outside the period are not counted", %{
      conn: conn,
      viewer: viewer,
      project: project,
      workflow: workflow
    } do
      failed_work_order(workflow, at: DateTime.add(DateTime.utc_now(), -3, :day))

      steps = fn days ->
        conn
        |> log_in_user(viewer)
        |> get(
          "/api/projects/#{project.id}/workflows/#{workflow.id}/health/steps",
          %{"days" => days}
        )
        |> json_response(200)
        |> Map.fetch!("jobs")
        |> Enum.sum_by(& &1["total"])
      end

      assert steps.("1") == 0
      assert steps.("7") == 1
    end
  end

  describe "cross-cutting refusals" do
    setup %{project: project, workflow: workflow} do
      paths = [
        "/projects/#{project.id}/health/workflows",
        "/projects/#{project.id}/health/outcomes",
        "/projects/#{project.id}/health/failures",
        "/projects/#{project.id}/health/runs",
        "/projects/#{project.id}/workflows/#{workflow.id}/health/steps"
      ]

      %{paths: paths}
    end

    test "role.none: a non-member is refused 403, whether or not the project exists",
         %{conn: conn, paths: paths} do
      stranger = insert(:user)
      unknown = "/projects/#{Ecto.UUID.generate()}/health/runs"

      for path <- [unknown | paths] do
        conn
        |> with_token(stranger)
        |> get("/api/v3" <> path)
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "auth.mfa_missing: a member without MFA on a project requiring it is refused",
         %{conn: conn, viewer: viewer, project: project, paths: paths} do
      project
      |> Ecto.Changeset.change(requires_mfa: true)
      |> Lightning.Repo.update!()

      for path <- paths do
        conn
        |> log_in_user(viewer)
        |> get("/api/" <> String.trim_leading(path, "/"))
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "project.scheduled_for_deletion: 409", %{
      conn: conn,
      viewer: viewer,
      project: project,
      paths: paths
    } do
      project
      |> Ecto.Changeset.change(scheduled_deletion: ~U[2026-01-01 00:00:00Z])
      |> Lightning.Repo.update!()

      for path <- paths do
        conn
        |> with_token(viewer)
        |> get("/api/v3" <> path)
        |> assert_problem(409, :scheduled_for_deletion, [])
      end
    end

    test "auth.missing_grant: a service account needs projects:write", %{
      conn: conn,
      paths: paths
    } do
      for path <- paths do
        conn
        |> with_service_account(["users:read"])
        |> elem(0)
        |> get("/api/v3" <> path)
        |> assert_problem(403, :insufficient_scope, [])

        assert conn
               |> with_service_account(["projects:write"])
               |> elem(0)
               |> get("/api/v3" <> path)
               |> json_response(200)
      end
    end

    test "the session routes refuse a request without a signed-in session", %{
      conn: conn,
      paths: paths
    } do
      for path <- paths do
        conn
        |> get("/api" <> path)
        |> assert_problem(401, :unauthenticated, [])
      end
    end

    test "a missing workflow is 404 to a member", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      conn
      |> with_token(viewer)
      |> get(
        "/api/v3/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}/health/steps"
      )
      |> assert_problem(404, :not_found, [])
    end
  end
end
