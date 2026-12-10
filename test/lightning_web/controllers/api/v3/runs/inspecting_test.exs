defmodule LightningWeb.API.V3.Runs.InspectingTest do
  @moduledoc """
  Inspecting a run: the run itself (`GET /api/v3/runs/:id`), its steps
  (`GET /api/v3/runs/:id/steps`), each step's input and output
  (`GET /api/v3/dataclips/:id`) and its logs (`GET /api/log_lines?run_id=`).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{project: project} do
    workflow = insert(:workflow, project: project)
    job = insert(:job, workflow: workflow)

    input =
      insert(:dataclip,
        project: project,
        type: :http_request,
        body: %{"in" => 1}
      )

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"out" => 2}
      )

    work_order = insert(:workorder, workflow: workflow, dataclip: input)

    run =
      insert(:run,
        work_order: work_order,
        dataclip: input,
        starting_job: job,
        state: :started,
        started_at: ~U[2024-01-01 10:00:00.000000Z]
      )

    step =
      insert(:step,
        job: job,
        input_dataclip: input,
        output_dataclip: output,
        runs: [run],
        started_at: ~U[2024-01-01 10:00:01.000000Z],
        exit_reason: "success"
      )

    %{job: job, input: input, output: output, run: run, step: step}
  end

  describe "reading a run" do
    @tag role: :viewer
    test "a viewer reads the run, with where it started", %{
      conn: conn,
      run: run,
      job: job
    } do
      body = conn |> get(~p"/api/v3/runs/#{run.id}") |> json_response(200)
      url = "#{LightningWeb.Endpoint.url()}/api/v3/runs/#{run.id}"

      assert body == %{
               "data" => %{
                 "type" => "runs",
                 "id" => run.id,
                 "attributes" => %{
                   "state" => "started",
                   "started_at" => "2024-01-01T10:00:00.000000Z",
                   "finished_at" => nil,
                   "priority" => "normal",
                   "error_type" => nil,
                   "inserted_at" =>
                     DateTime.to_iso8601(Lightning.Repo.reload!(run).inserted_at),
                   "work_order_id" => run.work_order_id,
                   "starting_job_id" => job.id,
                   "starting_trigger_id" => nil,
                   "created_by_id" => nil,
                   "snapshot_id" => run.snapshot_id
                 },
                 "relationships" => %{},
                 "links" => %{"self" => url}
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end
  end

  describe "listing a run's steps" do
    @tag role: :viewer
    test "lists the steps with their input and output ids", %{
      conn: conn,
      run: run,
      step: step,
      job: job,
      input: input,
      output: output
    } do
      body = conn |> get(~p"/api/v3/runs/#{run.id}/steps") |> json_response(200)

      assert body == %{
               "data" => [
                 %{
                   "type" => "steps",
                   "id" => step.id,
                   "attributes" => %{
                     "job_id" => job.id,
                     "exit_reason" => "success",
                     "error_type" => nil,
                     "started_at" => "2024-01-01T10:00:01.000000Z",
                     "finished_at" => nil,
                     "input_dataclip_id" => input.id,
                     "output_dataclip_id" => output.id
                   },
                   "relationships" => %{},
                   "links" => %{}
                 }
               ],
               "included" => [],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/v3/runs/#{run.id}/steps"
               }
             }
    end

    test "job_id narrows the list, and must be a UUID", %{conn: conn, run: run} do
      assert %{"data" => []} =
               conn
               |> get(
                 ~p"/api/v3/runs/#{run.id}/steps?job_id=#{Ecto.UUID.generate()}"
               )
               |> json_response(200)

      conn
      |> get(~p"/api/v3/runs/#{run.id}/steps?job_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        %{"parameter" => "job_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end
  end

  describe "reading a step's input and output" do
    @tag role: :viewer
    test "a viewer reads a dataclip with its body", %{
      conn: conn,
      output: output
    } do
      body =
        conn |> get(~p"/api/v3/dataclips/#{output.id}") |> json_response(200)

      url = "#{LightningWeb.Endpoint.url()}/api/v3/dataclips/#{output.id}"

      assert body == %{
               "data" => %{
                 "type" => "dataclips",
                 "id" => output.id,
                 "attributes" => %{
                   "name" => nil,
                   "type" => "step_result",
                   "project_id" => output.project_id,
                   "wiped_at" => nil,
                   "inserted_at" => DateTime.to_iso8601(output.inserted_at),
                   "updated_at" => DateTime.to_iso8601(output.updated_at),
                   "body" => %{"out" => 2}
                 },
                 "relationships" => %{},
                 "links" => %{"self" => url}
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end

    test "a wiped dataclip has no body", %{conn: conn, input: input} do
      input
      |> Ecto.Changeset.change(wiped_at: ~U[2024-02-01 00:00:00Z])
      |> Lightning.Repo.update!()

      assert %{
               "data" => %{"attributes" => %{"body" => nil, "wiped_at" => wiped}}
             } =
               conn
               |> get(~p"/api/v3/dataclips/#{input.id}")
               |> json_response(200)

      assert wiped == "2024-02-01T00:00:00Z"
    end
  end

  describe "reading the run's logs" do
    @tag role: :viewer
    test "the run's log lines are listed by run_id", %{
      conn: conn,
      run: run,
      step: step
    } do
      line = insert(:log_line, run: run, step: step, message: "hello")

      assert %{"data" => [%{"id" => id, "attributes" => attributes}]} =
               conn
               |> get(~p"/api/log_lines?run_id=#{run.id}")
               |> json_response(200)

      assert id == line.id
      assert attributes["message"] == "hello"
      assert attributes["run_id"] == run.id
    end
  end

  describe "who may reach it" do
    test "a caller outside the project gets the same 403 for a run, a dataclip, an unknown and a malformed id",
         %{conn: conn} do
      other = insert(:project)
      dataclip = insert(:dataclip, project: other)

      run =
        insert(:run,
          work_order:
            insert(:workorder, workflow: insert(:workflow, project: other)),
          dataclip: dataclip,
          starting_trigger: insert(:trigger)
        )

      for path <- [
            "/api/v3/runs/#{run.id}",
            "/api/v3/runs/#{run.id}/steps",
            "/api/v3/dataclips/#{dataclip.id}",
            "/api/v3/runs/#{Ecto.UUID.generate()}",
            "/api/v3/dataclips/#{Ecto.UUID.generate()}",
            "/api/v3/dataclips/nope"
          ] do
        conn |> get(path) |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
