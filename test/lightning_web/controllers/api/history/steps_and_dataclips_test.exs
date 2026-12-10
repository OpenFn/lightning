defmodule LightningWeb.API.History.StepsAndDataclipsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import LightningWeb.ApiReadHelpers
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp run_with_steps(project) do
    workflow = insert(:workflow, project: project)
    [job_a, job_b] = insert_list(2, :job, workflow: workflow)
    run = insert_run(workflow)
    input = insert(:dataclip, project: project)
    output = insert(:dataclip, project: project, type: :step_result)

    first =
      insert(:step,
        job: job_a,
        input_dataclip: input,
        output_dataclip: output,
        exit_reason: "success",
        started_at: ~U[2024-01-01 10:00:00.000000Z],
        finished_at: ~U[2024-01-01 10:00:01.000000Z]
      )

    second =
      insert(:step,
        job: job_b,
        input_dataclip: output,
        exit_reason: "fail",
        error_type: "JobError",
        started_at: ~U[2024-01-01 10:00:02.000000Z]
      )

    insert(:run_step, run: run, step: second)
    insert(:run_step, run: run, step: first)

    %{run: run, first: first, second: second, job_a: job_a}
  end

  describe "listing a run's steps" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    @tag role: :viewer
    test "a viewer gets the steps in the order they ran", %{
      conn: conn,
      project: project
    } do
      %{run: run, first: first, second: second, job_a: job_a} =
        run_with_steps(project)

      self = "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}/steps"

      assert conn |> get(~p"/api/runs/#{run.id}/steps") |> json_response(200) ==
               %{
                 "data" => [
                   %{
                     "type" => "steps",
                     "id" => first.id,
                     "attributes" => %{
                       "job_id" => job_a.id,
                       "exit_reason" => "success",
                       "error_type" => nil,
                       "started_at" => "2024-01-01T10:00:00.000000Z",
                       "finished_at" => "2024-01-01T10:00:01.000000Z",
                       "input_dataclip_id" => first.input_dataclip_id,
                       "output_dataclip_id" => first.output_dataclip_id
                     },
                     "relationships" => %{},
                     "links" => %{}
                   },
                   %{
                     "type" => "steps",
                     "id" => second.id,
                     "attributes" => %{
                       "job_id" => second.job_id,
                       "exit_reason" => "fail",
                       "error_type" => "JobError",
                       "started_at" => "2024-01-01T10:00:02.000000Z",
                       "finished_at" => nil,
                       "input_dataclip_id" => second.input_dataclip_id,
                       "output_dataclip_id" => nil
                     },
                     "relationships" => %{},
                     "links" => %{}
                   }
                 ],
                 "included" => [],
                 "links" => %{"self" => self}
               }
    end

    test "job_id narrows the steps to one job's", %{
      conn: conn,
      project: project
    } do
      %{run: run, first: first, job_a: job_a} = run_with_steps(project)

      assert %{"data" => [%{"id" => id}]} =
               conn
               |> get(~p"/api/runs/#{run.id}/steps?job_id=#{job_a.id}")
               |> json_response(200)

      assert id == first.id
    end

    test "a job_id that isn't a UUID is 400", %{conn: conn, project: project} do
      %{run: run} = run_with_steps(project)

      conn
      |> get(~p"/api/runs/#{run.id}/steps?job_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"parameter" => "job_id"})
      ])
    end

    test "who may reach it", %{conn: member, project: project} do
      %{run: run} = run_with_steps(project)
      %{run: guarded_run} = run_with_steps(insert(:project, requires_mfa: true))
      stranger = assign_bearer(member, insert(:user))
      {service_account, _} = with_service_account(member, ["projects:write"])
      unknown = Ecto.UUID.generate()

      for {caller, path, status, code, entries} <- [
            {stranger, "/api/runs/#{run.id}/steps", 403, :forbidden, []},
            {stranger, "/api/runs/#{unknown}/steps", 403, :forbidden, []},
            {stranger, "/api/runs/nope/steps", 403, :forbidden, []},
            {member, "/api/runs/#{unknown}/steps", 403, :forbidden, []},
            {member, "/api/runs/#{guarded_run.id}/steps", 403, :forbidden, []},
            {service_account, "/api/runs/#{unknown}/steps", 404, :not_found, []},
            {service_account, "/api/runs/nope/steps", 400, :invalid_parameter,
             [not_a_uuid_entry(%{"path" => "id"})]}
          ] do
        caller |> get(path) |> assert_problem(status, code, entries)
      end
    end

    test "the service account reads a run's steps", %{
      conn: conn,
      project: project
    } do
      %{run: run} = run_with_steps(project)
      {service_account, _} = with_service_account(conn, ["projects:write"])

      assert %{"data" => [_, _]} =
               service_account
               |> get(~p"/api/runs/#{run.id}/steps")
               |> json_response(200)
    end
  end

  describe "reading a dataclip" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    @tag role: :viewer
    test "a viewer reads it, with its body as JSON", %{
      conn: conn,
      project: project
    } do
      dataclip =
        insert(:dataclip,
          project: project,
          type: :saved_input,
          name: "my input",
          body: %{"a" => 1}
        )

      url = "#{LightningWeb.Endpoint.url()}/api/dataclips/#{dataclip.id}"

      assert conn |> get(~p"/api/dataclips/#{dataclip.id}") |> json_response(200) ==
               %{
                 "data" => %{
                   "type" => "dataclips",
                   "id" => dataclip.id,
                   "attributes" => %{
                     "name" => "my input",
                     "type" => "saved_input",
                     "project_id" => project.id,
                     "wiped_at" => nil,
                     "inserted_at" => DateTime.to_iso8601(dataclip.inserted_at),
                     "updated_at" => DateTime.to_iso8601(dataclip.updated_at),
                     "body" => %{"a" => 1}
                   },
                   "relationships" => %{},
                   "links" => %{"self" => url}
                 },
                 "included" => [],
                 "links" => %{"self" => url}
               }
    end

    test "values from the step's credential are masked", %{
      conn: conn,
      project: project,
      user: user
    } do
      credential =
        insert(:credential, user: user)
        |> with_body(%{body: %{"password" => "s3cr3t-value", "pin" => 123_456}})

      project_credential =
        insert(:project_credential, credential: credential, project: project)

      workflow = insert(:workflow, project: project)

      job =
        insert(:job, workflow: workflow, project_credential: project_credential)

      run = insert_run(workflow)

      output =
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: %{
            "token" => "s3cr3t-value",
            "pin" => 123_456,
            "list" => ["ok", "s3cr3t-value"],
            "fine" => 7
          }
        )

      step =
        insert(:step,
          job: job,
          output_dataclip: output,
          started_at: DateTime.utc_now()
        )

      insert(:run_step, run: run, step: step)

      assert %{"data" => %{"attributes" => %{"body" => body}}} =
               conn |> get(~p"/api/dataclips/#{output.id}") |> json_response(200)

      assert body == %{
               "token" => "***",
               "pin" => "***",
               "list" => ["ok", "***"],
               "fine" => 7
             }
    end

    test "in a project that keeps no data, a wiped dataclip has nothing to show",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          retention_policy: :erase_all,
          project_users: [%{user: user, role: :viewer}]
        )

      dataclip =
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: nil,
          wiped_at: ~U[2024-01-01 00:00:00Z]
        )

      assert %{
               "data" => %{
                 "attributes" => %{
                   "body" => nil,
                   "wiped_at" => "2024-01-01T00:00:00Z"
                 }
               }
             } =
               conn
               |> get(~p"/api/dataclips/#{dataclip.id}")
               |> json_response(200)
    end

    test "who may reach it", %{conn: member, project: project} do
      dataclip = insert(:dataclip, project: project)
      elsewhere = insert(:dataclip, project: insert(:project))
      stranger = assign_bearer(member, insert(:user))
      {service_account, _} = with_service_account(member, ["projects:write"])
      unknown = Ecto.UUID.generate()

      for {caller, path, status, code, entries} <- [
            {stranger, "/api/dataclips/#{dataclip.id}", 403, :forbidden, []},
            {stranger, "/api/dataclips/#{unknown}", 403, :forbidden, []},
            {stranger, "/api/dataclips/nope", 403, :forbidden, []},
            {member, "/api/dataclips/#{elsewhere.id}", 403, :forbidden, []},
            {member, "/api/dataclips/#{unknown}", 403, :forbidden, []},
            {member, "/api/dataclips/nope", 403, :forbidden, []},
            {service_account, "/api/dataclips/#{unknown}", 404, :not_found, []},
            {service_account, "/api/dataclips/nope", 400, :invalid_parameter,
             [not_a_uuid_entry(%{"path" => "id"})]}
          ] do
        caller |> get(path) |> assert_problem(status, code, entries)
      end
    end
  end
end
