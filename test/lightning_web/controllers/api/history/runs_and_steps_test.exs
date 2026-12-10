defmodule LightningWeb.API.History.RunsAndStepsTest do
  @moduledoc """
  HISTORY-02: a viewer can see a work order's runs and steps, and
  HISTORY-03: a viewer can view a dataclip.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  # A work order with one run of two steps; the second used a credential
  # whose values appear in its output.
  defp run_with_steps(project) do
    credential =
      insert(:credential, user: build(:user))
      |> with_body(%{body: %{"secret" => "s3cr3t-value"}})

    project_credential =
      insert(:project_credential, credential: credential, project: project)

    workflow = insert(:workflow, project: project)
    trigger = insert(:trigger, workflow: workflow)
    first_job = insert(:job, workflow: workflow)

    second_job =
      insert(:job, workflow: workflow, project_credential: project_credential)

    input =
      insert(:dataclip, project: project, type: :http_request, body: %{"a" => 1})

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"data" => %{"token" => "s3cr3t-value", "ok" => true}}
      )

    now = DateTime.utc_now()

    first =
      insert(:step,
        job: first_job,
        input_dataclip: input,
        exit_reason: "success",
        started_at: now
      )

    second =
      insert(:step,
        job: second_job,
        input_dataclip: input,
        output_dataclip: output,
        exit_reason: "success",
        started_at: DateTime.add(now, 1, :second)
      )

    run =
      insert(:run,
        work_order:
          build(:workorder,
            workflow: workflow,
            dataclip: input,
            trigger: trigger
          ),
        starting_trigger: trigger,
        dataclip: input,
        state: :success
      )

    insert(:run_step, run: run, step: second)
    insert(:run_step, run: run, step: first)

    %{run: run, first: first, second: second, output: output, input: input}
  end

  describe "a work order's runs and steps" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    @tag role: :viewer
    test "a viewer lists the work order's runs, then a run's steps in order", %{
      conn: conn,
      project: project
    } do
      %{run: run, first: first, second: second} = run_with_steps(project)

      runs =
        conn
        |> get(~p"/api/projects/#{project}/runs",
          work_order_id: run.work_order_id
        )
        |> json_response(200)

      assert Enum.map(runs["data"], & &1["id"]) == [run.id]

      body = conn |> get("/api/runs/#{run.id}/steps") |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [first.id, second.id]

      assert %{
               "type" => "steps",
               "attributes" => %{
                 "job_id" => job_id,
                 "exit_reason" => "success",
                 "error_type" => nil,
                 "started_at" => _,
                 "finished_at" => nil,
                 "input_dataclip_id" => _,
                 "output_dataclip_id" => output_id
               }
             } = List.last(body["data"])

      assert job_id == second.job_id
      assert output_id == second.output_dataclip_id

      assert conn
             |> get("/api/runs/#{run.id}/steps", job_id: first.job_id)
             |> json_response(200)
             |> Map.fetch!("data")
             |> Enum.map(& &1["id"]) == [first.id]
    end

    test "a job_id that isn't a UUID is refused", %{conn: conn, project: project} do
      %{run: run} = run_with_steps(project)

      conn
      |> get("/api/runs/#{run.id}/steps", job_id: "nope")
      |> assert_problem(400, :invalid_parameter, [
        %{"parameter" => "job_id", "code" => "type", "detail" => "is invalid"}
      ])
    end

    test "a stranger hears 403 for a run that exists and one that doesn't", %{
      conn: conn,
      project: project
    } do
      %{run: run} = run_with_steps(project)
      stranger = assign_bearer(conn, insert(:user))

      for id <- [run.id, Ecto.UUID.generate(), "not-a-uuid"] do
        stranger
        |> get("/api/runs/#{id}/steps")
        |> assert_problem(403, :forbidden)
      end
    end

    test "a member who hasn't set up the project's MFA is refused", %{conn: conn} do
      user = insert(:user)

      project =
        insert(:project, requires_mfa: true, project_users: [%{user: user}])

      %{run: run} = run_with_steps(project)

      conn
      |> assign_bearer(user)
      |> get("/api/runs/#{run.id}/steps")
      |> assert_problem(403, :forbidden)
    end

    test "a run in a project scheduled for deletion is refused", %{
      conn: conn,
      user: user
    } do
      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: user, role: :owner}]
        )

      %{run: run} = run_with_steps(project)

      conn
      |> get("/api/runs/#{run.id}/steps")
      |> assert_problem(409, :scheduled_for_deletion)
    end

    test "the service account is refused", %{conn: conn, project: project} do
      %{run: run} = run_with_steps(project)

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account
      |> get("/api/runs/#{run.id}/steps")
      |> assert_problem(403, :forbidden)
    end
  end

  describe "viewing a dataclip" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    @tag role: :viewer
    test "a viewer reads a step's output with credential values masked", %{
      conn: conn,
      project: project
    } do
      %{output: output} = run_with_steps(project)

      body = conn |> get("/api/dataclips/#{output.id}") |> json_response(200)

      assert %{
               "data" => %{
                 "type" => "dataclips",
                 "id" => id,
                 "attributes" => %{
                   "type" => "step_result",
                   "name" => nil,
                   "project_id" => project_id,
                   "wiped_at" => nil,
                   "body" => %{"data" => %{"token" => token, "ok" => true}}
                 }
               }
             } = body

      assert id == output.id
      assert project_id == project.id
      refute token == "s3cr3t-value"
      refute Jason.encode!(body) =~ "s3cr3t-value"
    end

    @tag role: :viewer
    test "a wiped dataclip, as in a project that keeps no data, shows nothing",
         %{
           conn: conn,
           project: project
         } do
      project
      |> Ecto.Changeset.change(retention_policy: :erase_all)
      |> Lightning.Repo.update!()

      dataclip =
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: nil,
          wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      assert %{"attributes" => %{"body" => nil, "wiped_at" => wiped_at}} =
               conn
               |> get("/api/dataclips/#{dataclip.id}")
               |> json_response(200)
               |> Map.fetch!("data")

      assert wiped_at
    end

    test "a stranger hears 403 whether or not the dataclip exists", %{
      conn: conn,
      project: project
    } do
      %{output: output} = run_with_steps(project)
      stranger = assign_bearer(conn, insert(:user))

      for id <- [output.id, Ecto.UUID.generate(), "not-a-uuid"] do
        stranger
        |> get("/api/dataclips/#{id}")
        |> assert_problem(403, :forbidden)
      end
    end

    test "the service account is refused", %{conn: conn, project: project} do
      %{output: output} = run_with_steps(project)

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account
      |> get("/api/dataclips/#{output.id}")
      |> assert_problem(403, :forbidden)
    end
  end
end
