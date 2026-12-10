defmodule LightningWeb.API.V3.Runs.CancellingAndRetryingTest do
  @moduledoc """
  Cancelling a queued run (`PATCH /api/v3/runs/:id`) and retrying a run from
  one of its steps (`POST /api/v3/runs/:id/retries`).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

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

    %{workflow: workflow, job: job, dataclip: dataclip, run: run}
  end

  defp cancel_doc(run, state),
    do: %{
      "data" => %{
        "type" => "runs",
        "id" => run.id,
        "attributes" => %{"state" => state}
      }
    }

  defp retry_doc(step_id),
    do: %{"data" => %{"type" => "runs", "attributes" => %{"step_id" => step_id}}}

  describe "cancelling" do
    test "cancels a run no worker has claimed", %{conn: conn, run: run} do
      conn =
        patch(conn, ~p"/api/v3/runs/#{run.id}", cancel_doc(run, "cancelled"))

      assert %{
               "data" => %{
                 "type" => "runs",
                 "id" => id,
                 "attributes" => %{"state" => "cancelled"}
               }
             } = json_response(conn, 200)

      assert id == run.id
      assert Repo.get!(Run, run.id).state == :cancelled
    end

    test "a run a worker has claimed can't be cancelled", %{
      conn: conn,
      run: run
    } do
      run |> Ecto.Changeset.change(state: :started) |> Repo.update!()

      conn
      |> patch(~p"/api/v3/runs/#{run.id}", cancel_doc(run, "cancelled"))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/state",
          "code" => "not_allowed",
          "detail" => "only a run no worker has claimed can be cancelled"
        }
      ])

      assert Repo.get!(Run, run.id).state == :started
    end

    test "only the cancelled state is accepted", %{conn: conn, run: run} do
      conn
      |> patch(~p"/api/v3/runs/#{run.id}", cancel_doc(run, "success"))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/state",
          "code" => "not_allowed",
          "detail" => ~s(must be "cancelled")
        }
      ])
    end

    @tag role: :viewer
    test "a viewer may not cancel", %{conn: conn, run: run} do
      conn
      |> patch(~p"/api/v3/runs/#{run.id}", cancel_doc(run, "cancelled"))
      |> assert_problem(403, :forbidden, [])

      assert Repo.get!(Run, run.id).state == :available
    end

    test "a run in a project the caller isn't in is 403, as is an unknown id",
         %{conn: conn} do
      other_run =
        insert(:run,
          work_order: insert(:workorder, workflow: insert(:workflow)),
          dataclip: insert(:dataclip),
          starting_trigger: insert(:trigger)
        )

      for id <- [other_run.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> patch("/api/v3/runs/#{id}", cancel_doc(%{id: id}, "cancelled"))
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "retrying" do
    setup %{run: run, job: job, dataclip: dataclip} do
      run |> Ecto.Changeset.change(state: :failed) |> Repo.update!()
      step = insert(:step, job: job, input_dataclip: dataclip, runs: [run])
      %{step: step}
    end

    test "adds a run to the same work order, from the step's input", %{
      conn: conn,
      run: run,
      step: step,
      job: job,
      dataclip: dataclip,
      user: user
    } do
      conn = post(conn, ~p"/api/v3/runs/#{run.id}/retries", retry_doc(step.id))

      assert %{
               "data" => %{
                 "type" => "runs",
                 "id" => new_id,
                 "attributes" => attrs
               }
             } =
               json_response(conn, 201)

      new_run = Repo.get!(Run, new_id)
      assert new_id != run.id
      assert new_run.work_order_id == run.work_order_id
      assert new_run.starting_job_id == job.id
      assert new_run.dataclip_id == dataclip.id
      assert new_run.created_by_id == user.id
      assert attrs["work_order_id"] == run.work_order_id
    end

    test "is refused when the step's input has been erased", %{
      conn: conn,
      run: run,
      step: step,
      dataclip: dataclip
    } do
      dataclip
      |> Ecto.Changeset.change(
        wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      conn
      |> post(~p"/api/v3/runs/#{run.id}/retries", retry_doc(step.id))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/step_id",
          "code" => "dataclip_wiped",
          "detail" => "the step's input has been erased"
        }
      ])
    end

    test "is refused in a project that keeps no input or output data", %{
      conn: conn,
      run: run,
      step: step,
      project: project
    } do
      project
      |> Ecto.Changeset.change(retention_policy: :erase_all)
      |> Repo.update!()

      conn
      |> post(~p"/api/v3/runs/#{run.id}/retries", retry_doc(step.id))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/step_id",
          "code" => "dataclip_wiped",
          "detail" => "the step's input has been erased"
        }
      ])

      assert Repo.aggregate(Run, :count) == 1
    end

    test "a step that isn't in the run is refused", %{conn: conn, run: run} do
      for {step_id, code, detail} <- [
            {insert(:step).id, "not_found", "names nothing you can see"},
            {nil, "required", "can't be blank"}
          ] do
        conn
        |> post(~p"/api/v3/runs/#{run.id}/retries", retry_doc(step_id))
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/step_id",
            "code" => code,
            "detail" => detail
          }
        ])
      end
    end

    test "a run of a deleted workflow is 409", %{
      conn: conn,
      run: run,
      step: step,
      workflow: workflow
    } do
      workflow
      |> Ecto.Changeset.change(
        deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      conn
      |> post(~p"/api/v3/runs/#{run.id}/retries", retry_doc(step.id))
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    @tag role: :viewer
    test "a viewer may not retry", %{conn: conn, run: run, step: step} do
      conn
      |> post(~p"/api/v3/runs/#{run.id}/retries", retry_doc(step.id))
      |> assert_problem(403, :forbidden, [])
    end
  end
end
