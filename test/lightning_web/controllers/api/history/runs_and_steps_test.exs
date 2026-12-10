defmodule LightningWeb.API.History.RunsAndStepsTest do
  @moduledoc "HISTORY-02: Viewer can see a work order's runs and steps."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Repo

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    workflow = insert(:workflow, project: project)
    first_job = insert(:job, workflow: workflow)
    second_job = insert(:job, workflow: workflow)

    run = insert_run(workflow, state: :success)

    second =
      insert(:step,
        job: second_job,
        exit_reason: "fail",
        error_type: "RuntimeError",
        started_at: ~U[2024-01-01 10:01:00.000000Z],
        finished_at: ~U[2024-01-01 10:02:00.000000Z]
      )

    first =
      insert(:step,
        job: first_job,
        exit_reason: "success",
        started_at: ~U[2024-01-01 10:00:00.000000Z],
        finished_at: ~U[2024-01-01 10:00:30.000000Z],
        output_dataclip: build(:dataclip, project: project)
      )

    for step <- [second, first],
        do: Repo.insert!(%Lightning.RunStep{run_id: run.id, step_id: step.id})

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(viewer)

    {:ok,
     conn: conn,
     project: project,
     run: run,
     first: first,
     second: second,
     first_job: first_job}
  end

  test "a viewer lists a run's steps in the order they ran", %{
    conn: conn,
    run: run,
    first: first,
    second: second,
    first_job: first_job
  } do
    body = conn |> get(~p"/api/runs/#{run.id}/steps") |> json_response(200)

    assert Enum.map(body["data"], & &1["id"]) == [first.id, second.id]

    assert hd(body["data"]) == %{
             "type" => "steps",
             "id" => first.id,
             "attributes" => %{
               "job_id" => first_job.id,
               "exit_reason" => "success",
               "error_type" => nil,
               "started_at" => "2024-01-01T10:00:00.000000Z",
               "finished_at" => "2024-01-01T10:00:30.000000Z",
               "input_dataclip_id" => first.input_dataclip_id,
               "output_dataclip_id" => first.output_dataclip_id
             },
             "relationships" => %{},
             "links" => %{}
           }
  end

  test "job_id narrows the steps to one job's", %{
    conn: conn,
    run: run,
    first: first,
    first_job: first_job
  } do
    assert conn
           |> get(~p"/api/runs/#{run.id}/steps?job_id=#{first_job.id}")
           |> json_response(200)
           |> Map.fetch!("data")
           |> Enum.map(& &1["id"]) == [first.id]

    conn
    |> get(~p"/api/runs/#{run.id}/steps?job_id=nope")
    |> assert_problem(400, :invalid_parameter)
  end

  test "a work order's runs are listed by work_order_id", %{conn: conn, run: run} do
    assert conn
           |> get(~p"/api/runs?work_order_id=#{run.work_order_id}")
           |> json_response(200)
           |> Map.fetch!("data")
           |> Enum.map(& &1["id"]) == [run.id]
  end

  test "a stranger hears 403 for a run, a missing run and a malformed id", %{
    conn: conn,
    run: run
  } do
    stranger = assign_bearer(conn, insert(:user))

    for path <- [
          ~p"/api/runs/#{run.id}/steps",
          ~p"/api/runs/#{Ecto.UUID.generate()}/steps",
          "/api/runs/not-a-uuid/steps"
        ] do
      stranger |> get(path) |> assert_problem(403, :forbidden)
    end
  end

  test "the service account is refused: the route takes a person's token", %{
    conn: conn,
    run: run
  } do
    {service_account, _account} = with_service_account(conn, ["projects:write"])

    service_account
    |> get(~p"/api/runs/#{run.id}/steps")
    |> assert_problem(403, :forbidden)
  end

  test "a member of a project requiring MFA they lack is 403", %{conn: conn} do
    user = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: user, role: :viewer}]
      )

    run = insert_run(project)

    conn
    |> assign_bearer(user)
    |> get(~p"/api/runs/#{run.id}/steps")
    |> assert_problem(403, :forbidden)
  end
end
