defmodule LightningWeb.API.Runs.CancellingAndRetryingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  import Ecto.Query

  alias Lightning.Repo
  alias Lightning.Run

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{project: project} do
    workflow = insert(:workflow, project: project) |> with_snapshot()
    job = insert(:job, workflow: workflow)
    dataclip = insert(:dataclip, project: project)
    work_order = insert(:workorder, workflow: workflow, dataclip: dataclip)

    run =
      insert(:run,
        work_order: work_order,
        dataclip: dataclip,
        starting_job: job,
        state: :available
      )

    step = insert(:step, job: job, input_dataclip: dataclip, runs: [run])

    %{
      workflow: workflow,
      job: job,
      dataclip: dataclip,
      work_order: work_order,
      run: run,
      step: step
    }
  end

  defp run_url(run), do: "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}"

  defp run_document(run) do
    %{
      "data" => %{
        "type" => "runs",
        "id" => run.id,
        "relationships" => %{},
        "links" => %{"self" => run_url(run)},
        "attributes" => %{
          "state" => to_string(run.state),
          "started_at" => run.started_at && DateTime.to_iso8601(run.started_at),
          "finished_at" =>
            run.finished_at && DateTime.to_iso8601(run.finished_at),
          "priority" => to_string(run.priority),
          "error_type" => run.error_type
        }
      },
      "included" => [],
      "links" => %{"self" => run_url(run)}
    }
  end

  describe "cancelling a run" do
    test "a queued run is cancelled and answered", %{conn: conn, run: run} do
      conn = patch(conn, ~p"/api/runs/#{run}", %{state: "cancelled"})

      cancelled = Repo.reload!(run)
      assert cancelled.state == :cancelled
      assert json_response(conn, 200) == run_document(cancelled)
    end

    test "a run a worker has claimed can't be cancelled", %{
      conn: conn,
      run: run
    } do
      for state <- [:claimed, :started, :success, :cancelled] do
        run |> Ecto.Changeset.change(state: state) |> Repo.update!()

        conn
        |> patch(~p"/api/runs/#{run}", %{state: "cancelled"})
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/state",
            "code" => "not_allowed",
            "detail" => "a worker has already claimed this run"
          }
        ])

        assert Repo.reload!(run).state == state
      end
    end

    test "a body asking for anything but cancelled is 422", %{
      conn: conn,
      run: run
    } do
      for {body, entries} <- [
            {%{state: "success"},
             [
               %{
                 "pointer" => "#/state",
                 "code" => "not_allowed",
                 "detail" => "can only be cancelled"
               }
             ]},
            {%{},
             [
               %{
                 "pointer" => "#/state",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{state: "cancelled", priority: "immediate"},
             [
               %{
                 "pointer" => "#/priority",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        conn
        |> patch(~p"/api/runs/#{run}", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.reload!(run).state == :available
    end
  end

  describe "retrying a run" do
    test "from a step adds a run to the same work order, on the step's input",
         %{conn: conn, run: run, step: step} = context do
      conn = post(conn, ~p"/api/runs/#{run}/retries", %{step_id: step.id})

      [new_run] =
        Repo.all(
          from(r in Run,
            where: r.work_order_id == ^context.work_order.id and r.id != ^run.id
          )
        )

      assert json_response(conn, 201) == run_document(new_run)
      assert new_run.starting_job_id == context.job.id
      assert new_run.dataclip_id == context.dataclip.id
      assert new_run.created_by_id == context.user.id
    end

    test "is refused when the step's input has been erased", %{
      conn: conn,
      run: run,
      step: step,
      dataclip: dataclip
    } do
      dataclip
      |> Ecto.Changeset.change(wiped_at: DateTime.utc_now(:second))
      |> Repo.update!()

      conn
      |> post(~p"/api/runs/#{run}/retries", %{step_id: step.id})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/step_id",
          "code" => "dataclip_wiped",
          "detail" => "cannot retry run using a wiped dataclip"
        }
      ])

      assert Repo.aggregate(Run, :count) == 1
    end

    test "is refused in a project that keeps no inputs or outputs", %{
      conn: conn,
      project: project,
      run: run,
      step: step
    } do
      project
      |> Ecto.Changeset.change(retention_policy: :erase_all)
      |> Repo.update!()

      conn
      |> post(~p"/api/runs/#{run}/retries", %{step_id: step.id})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/step_id",
          "code" => "dataclip_wiped",
          "detail" => "has had its input erased"
        }
      ])

      assert Repo.aggregate(Run, :count) == 1
    end

    test "a step that isn't in the run, or no step, is 422", %{
      conn: conn,
      run: run
    } do
      other_step = insert(:step)

      for {body, entries} <- [
            {%{step_id: other_step.id},
             [
               %{
                 "pointer" => "#/step_id",
                 "code" => "not_found",
                 "detail" => "is not a step of this run"
               }
             ]},
            {%{step_id: 12},
             [
               %{
                 "pointer" => "#/step_id",
                 "code" => "type",
                 "detail" => "is not a UUID"
               }
             ]},
            {%{},
             [
               %{
                 "pointer" => "#/step_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]}
          ] do
        conn
        |> post(~p"/api/runs/#{run}/retries", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.aggregate(Run, :count) == 1
    end

    test "a deleted workflow is 409", %{
      conn: conn,
      workflow: workflow,
      run: run,
      step: step
    } do
      workflow
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Repo.update!()

      conn
      |> post(~p"/api/runs/#{run}/retries", %{step_id: step.id})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "run limits are 429 or 402 and add no run", %{
      conn: conn,
      run: run,
      step: step
    } do
      for {reason, status, code} <- [
            {:too_many_runs, 429, :too_many_runs},
            {:runs_hard_limit, 402, :exceeds_limit}
          ] do
        Mox.stub(
          Lightning.Extensions.MockUsageLimiter,
          :limit_action,
          fn %{type: :new_run}, _context ->
            {:error, reason, %Lightning.Extensions.Message{text: "no"}}
          end
        )

        conn
        |> post(~p"/api/runs/#{run}/retries", %{step_id: step.id})
        |> assert_problem(status, code, [])
      end

      assert Repo.aggregate(Run, :count) == 1
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the run exists",
         %{conn: conn, project: project, run: run, step: step} do
      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      {service_account, _} = with_service_account(conn, ["projects:write"])

      refused = [
        assign_bearer(conn, viewer),
        assign_bearer(conn, insert(:user)),
        service_account
      ]

      for caller <- refused,
          id <- [run.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> patch("/api/runs/#{id}", %{state: "cancelled"})
        |> assert_problem(403, :forbidden, [])

        caller
        |> post("/api/runs/#{id}/retries", %{step_id: step.id})
        |> assert_problem(403, :forbidden, [])
      end

      # The top-level run's parent is the instance, so only the service
      # account may learn which runs exist; it is refused these routes.
      for id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> patch("/api/runs/#{id}", %{state: "cancelled"})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.reload!(run).state == :available
      assert Repo.aggregate(Run, :count) == 1
    end
  end
end
