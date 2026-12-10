defmodule LightningWeb.API.Runs.InspectingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiRunsHelpers

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    project = insert(:project)
    {viewer, _user} = as_role(conn, project, :viewer)
    records = ran_workflow(project)

    project
    |> finished_run(records, :success)
    |> Map.merge(%{
      conn: conn,
      viewer: viewer,
      project: project,
      records: records
    })
  end

  defp step_json(step) do
    %{
      "type" => "steps",
      "id" => step.id,
      "relationships" => %{},
      "links" => %{},
      "attributes" => %{
        "job_id" => step.job_id,
        "exit_reason" => step.exit_reason,
        "error_type" => nil,
        "started_at" => DateTime.to_iso8601(step.started_at),
        "finished_at" => DateTime.to_iso8601(step.finished_at),
        "input_dataclip_id" => step.input_dataclip_id,
        "output_dataclip_id" => step.output_dataclip_id
      }
    }
  end

  describe "reading a run's steps" do
    test "a viewer gets every step in the order they ran", %{
      viewer: viewer,
      run: run,
      step_one: step_one,
      step_two: step_two
    } do
      conn = get(viewer, "/api/runs/#{run.id}/steps")

      assert json_response(conn, 200) == %{
               "data" => [step_json(step_one), step_json(step_two)],
               "included" => [],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}/steps"
               }
             }
    end

    test "job_id narrows to that job's steps, and must be a UUID", %{
      viewer: viewer,
      run: run,
      step_two: step_two,
      records: records
    } do
      assert viewer
             |> get("/api/runs/#{run.id}/steps?job_id=#{records.second.id}")
             |> json_response(200)
             |> Map.fetch!("data") == [step_json(step_two)]

      viewer
      |> get("/api/runs/#{run.id}/steps?job_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"parameter" => "job_id"})
      ])
    end
  end

  describe "reading a dataclip" do
    test "a viewer gets a step's input with its body", %{
      viewer: viewer,
      input: input,
      project: project
    } do
      conn = get(viewer, "/api/dataclips/#{input.id}")
      url = "#{LightningWeb.Endpoint.url()}/api/dataclips/#{input.id}"

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "dataclips",
                 "id" => input.id,
                 "relationships" => %{},
                 "links" => %{"self" => url},
                 "attributes" => %{
                   "name" => nil,
                   "type" => "http_request",
                   "project_id" => project.id,
                   "wiped_at" => nil,
                   "inserted_at" => DateTime.to_iso8601(input.inserted_at),
                   "updated_at" => DateTime.to_iso8601(input.updated_at),
                   "body" => %{"data" => %{"n" => 1}, "request" => nil}
                 }
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end

    test "a wiped dataclip says when, and its body's contents are null", %{
      viewer: viewer,
      project: project
    } do
      wiped =
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: nil,
          wiped_at: ~U[2024-01-01 00:00:00Z]
        )

      attributes =
        viewer
        |> get("/api/dataclips/#{wiped.id}")
        |> json_response(200)
        |> get_in(["data", "attributes"])

      assert Map.take(attributes, ["wiped_at", "body"]) == %{
               "wiped_at" => "2024-01-01T00:00:00Z",
               "body" => nil
             }
    end
  end

  describe "reading a run's logs" do
    test "a viewer lists the run's log lines", %{viewer: viewer, run: run} do
      line = insert(:log_line, run: run, message: "hello")

      assert [%{"id" => id, "attributes" => %{"message" => "hello"}}] =
               viewer
               |> get("/api/log_lines?run_id=#{run.id}")
               |> json_response(200)
               |> Map.fetch!("data")

      assert id == line.id
    end
  end

  describe "who may reach it" do
    test "strangers and the service account get the same 403 whether or not the run or dataclip exists",
         %{conn: conn, viewer: viewer, project: project, run: run, input: input} do
      unknown = Ecto.UUID.generate()

      callers =
        conn
        |> refused_callers(project)
        |> Keyword.delete(:viewer)

      for {_label, caller} <- callers,
          path <- [
            "/api/runs/#{run.id}/steps",
            "/api/runs/#{unknown}/steps",
            "/api/runs/nope/steps",
            "/api/dataclips/#{input.id}",
            "/api/dataclips/#{unknown}",
            "/api/dataclips/nope"
          ] do
        caller |> get(path) |> assert_problem(403, :forbidden, [])
      end

      # Only the service account may learn which runs and dataclips exist.
      for path <- ["/api/runs/#{unknown}/steps", "/api/dataclips/nope"] do
        viewer |> get(path) |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
