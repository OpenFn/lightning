defmodule LightningWeb.API.Runs.InspectingARunTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  import Ecto.Query

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :as_viewer, :create_project_for_current_user]

  defp as_viewer(_context), do: %{role: :viewer}

  setup %{project: project} do
    workflow = insert(:workflow, project: project) |> with_snapshot()
    first = insert(:job, workflow: workflow)
    second = insert(:job, workflow: workflow)

    input =
      insert(:dataclip,
        project: project,
        type: :http_request,
        body: %{"patient" => 7},
        request: %{"method" => "POST"}
      )

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"ok" => true}
      )

    work_order = insert(:workorder, workflow: workflow, dataclip: input)

    run =
      insert(:run,
        work_order: work_order,
        dataclip: input,
        starting_job: first,
        state: :started
      )

    later =
      insert(:step,
        job: second,
        input_dataclip: output,
        runs: [run],
        started_at: ~U[2026-01-01 10:01:00.000000Z]
      )

    earlier =
      insert(:step,
        job: first,
        input_dataclip: input,
        output_dataclip: output,
        runs: [run],
        exit_reason: "success",
        started_at: ~U[2026-01-01 10:00:00.000000Z],
        finished_at: ~U[2026-01-01 10:00:30.000000Z]
      )

    %{
      run: run,
      first: first,
      earlier: earlier,
      later: later,
      input: input,
      output: output
    }
  end

  defp step_resource(step) do
    %{
      "type" => "steps",
      "id" => step.id,
      "relationships" => %{},
      "links" => %{},
      "attributes" => %{
        "job_id" => step.job_id,
        "exit_reason" => step.exit_reason,
        "error_type" => step.error_type,
        "started_at" => step.started_at && DateTime.to_iso8601(step.started_at),
        "finished_at" =>
          step.finished_at && DateTime.to_iso8601(step.finished_at),
        "input_dataclip_id" => step.input_dataclip_id,
        "output_dataclip_id" => step.output_dataclip_id
      }
    }
  end

  defp dataclip_url(dataclip),
    do: "#{LightningWeb.Endpoint.url()}/api/dataclips/#{dataclip.id}"

  describe "reading a run's steps" do
    test "lists them in the order they ran", %{conn: conn, run: run} = context do
      assert conn |> get(~p"/api/runs/#{run}/steps") |> json_response(200) ==
               %{
                 "data" => [
                   step_resource(context.earlier),
                   step_resource(context.later)
                 ],
                 "included" => [],
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}/steps"
                 }
               }
    end

    test "job_id narrows them to one job's steps",
         %{conn: conn, run: run} = context do
      body =
        conn
        |> get(~p"/api/runs/#{run}/steps?job_id=#{context.first.id}")
        |> json_response(200)

      assert body["data"] == [step_resource(context.earlier)]
    end

    test "a job_id that isn't a UUID is 400", %{conn: conn, run: run} do
      conn
      |> get(~p"/api/runs/#{run}/steps?job_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"parameter" => "job_id"})
      ])
    end
  end

  describe "reading a dataclip" do
    test "answers its body, an http request's with the request", %{
      conn: conn,
      project: project,
      input: input
    } do
      input = Repo.reload!(input)

      assert conn |> get(~p"/api/dataclips/#{input}") |> json_response(200) ==
               %{
                 "data" => %{
                   "type" => "dataclips",
                   "id" => input.id,
                   "relationships" => %{},
                   "links" => %{"self" => dataclip_url(input)},
                   "attributes" => %{
                     "name" => nil,
                     "type" => "http_request",
                     "project_id" => project.id,
                     "wiped_at" => nil,
                     "inserted_at" => DateTime.to_iso8601(input.inserted_at),
                     "updated_at" => DateTime.to_iso8601(input.updated_at),
                     "body" => %{
                       "data" => %{"patient" => 7},
                       "request" => %{"method" => "POST"}
                     }
                   }
                 },
                 "included" => [],
                 "links" => %{"self" => dataclip_url(input)}
               }
    end

    test "a wiped dataclip says when, and its body's contents are null", %{
      conn: conn,
      input: input,
      output: output
    } do
      for dataclip <- [input, output] do
        Repo.update_all(
          Lightning.Invocation.Query.wipe_dataclips(
            from(d in Dataclip, where: d.id == ^dataclip.id)
          ),
          []
        )
      end

      input_body =
        conn |> get(~p"/api/dataclips/#{input}") |> json_response(200)

      output_body =
        conn |> get(~p"/api/dataclips/#{output}") |> json_response(200)

      assert input_body["data"]["attributes"]["body"] == %{
               "data" => nil,
               "request" => nil
             }

      assert output_body["data"]["attributes"]["body"] == nil
      assert input_body["data"]["attributes"]["wiped_at"]
    end
  end

  describe "who may reach it" do
    test "strangers and the service account get the same 403 whether or not the record exists",
         %{conn: conn, run: run, input: input} do
      {service_account, _} = with_service_account(conn, ["projects:write"])
      stranger = assign_bearer(conn, insert(:user))

      for caller <- [stranger, service_account],
          {run_id, dataclip_id} <- [
            {run.id, input.id},
            {Ecto.UUID.generate(), Ecto.UUID.generate()},
            {"not-a-uuid", "not-a-uuid"}
          ] do
        caller
        |> get("/api/runs/#{run_id}/steps")
        |> assert_problem(403, :forbidden, [])

        caller
        |> get("/api/dataclips/#{dataclip_id}")
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a member gets 403 for a dataclip in another project", %{
      conn: conn
    } do
      elsewhere = insert(:dataclip)

      conn
      |> get(~p"/api/dataclips/#{elsewhere}")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
