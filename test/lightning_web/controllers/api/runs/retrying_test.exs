defmodule LightningWeb.API.Runs.RetryingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiRunsHelpers

  alias Lightning.Repo
  alias Lightning.Run

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    project = insert(:project)
    {editor, user} = as_role(conn, project, :editor)
    records = ran_workflow(project)
    finished = finished_run(project, records, :failed)

    Map.merge(finished, %{
      conn: conn,
      editor: editor,
      user: user,
      project: project,
      records: records
    })
  end

  defp runs_of(work_order) do
    Repo.all(Ecto.assoc(work_order, :runs))
  end

  describe "retrying a run" do
    test "from a step adds a run to the same work order, with that step's input",
         %{
           editor: editor,
           run: run,
           step_two: step_two,
           middle: middle,
           work_order: work_order,
           records: records,
           user: user,
           step_one: step_one
         } do
      conn =
        post(editor, "/api/runs/#{run.id}/retries", %{"step_id" => step_two.id})

      new_run =
        Repo.get!(Run, json_response(conn, 201)["data"]["id"])
        |> Repo.preload(:steps)

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "runs",
                 "id" => new_run.id,
                 "relationships" => %{},
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/runs/#{new_run.id}"
                 },
                 "attributes" => %{
                   "state" => "available",
                   "started_at" => nil,
                   "finished_at" => nil,
                   "priority" => "immediate",
                   "error_type" => nil
                 }
               },
               "included" => [],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/runs/#{new_run.id}"
               }
             }

      assert new_run.work_order_id == work_order.id
      assert new_run.dataclip_id == middle.id
      assert new_run.starting_job_id == records.second.id
      assert new_run.created_by_id == user.id
      # The step before the chosen one is carried over, not run again.
      assert Enum.map(new_run.steps, & &1.id) == [step_one.id]
      assert length(runs_of(work_order)) == 2
    end

    test "a step whose input has been erased can't be retried, as in a project that keeps no data",
         %{editor: editor, run: run, step_one: step_one, input: input} do
      input
      |> Ecto.Changeset.change(
        wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      editor
      |> post("/api/runs/#{run.id}/retries", %{"step_id" => step_one.id})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/step_id",
          "code" => "dataclip_wiped",
          "detail" => "cannot retry run using a wiped dataclip"
        }
      ])
    end

    test "a step_id that names no step of this run, or isn't one, is 422", %{
      editor: editor,
      run: run,
      work_order: work_order
    } do
      other_step = insert(:step)

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/step_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{"step_id" => other_step.id},
             [
               %{
                 "pointer" => "#/step_id",
                 "code" => "not_found",
                 "detail" => "is not a step of this run"
               }
             ]},
            {%{"step_id" => "nope"},
             [not_a_uuid_entry(%{"pointer" => "#/step_id"})]}
          ] do
        editor
        |> post("/api/runs/#{run.id}/retries", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert length(runs_of(work_order)) == 1
    end

    test "a deleted workflow's run is 409", %{
      editor: editor,
      run: run,
      step_one: step_one,
      records: records
    } do
      records.workflow
      |> Ecto.Changeset.change(
        deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      editor
      |> post("/api/runs/#{run.id}/retries", %{"step_id" => step_one.id})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a run limit refuses the retry", %{
      editor: editor,
      run: run,
      step_one: step_one,
      work_order: work_order
    } do
      for {reason, status, code} <- [
            {:too_many_runs, 429, :too_many_runs},
            {:unknown_future_reason, 402, :exceeds_limit}
          ] do
        Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _, _ ->
          {:error, reason, %Lightning.Extensions.Message{text: "nope"}}
        end)

        editor
        |> post("/api/runs/#{run.id}/retries", %{"step_id" => step_one.id})
        |> assert_problem(status, code, [])
      end

      assert length(runs_of(work_order)) == 1
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the run exists",
         %{conn: conn, project: project, run: run, step_one: step_one} do
      for {_label, caller} <- refused_callers(conn, project),
          id <- [run.id, Ecto.UUID.generate(), "nope"] do
        caller
        |> post("/api/runs/#{id}/retries", %{"step_id" => step_one.id})
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
