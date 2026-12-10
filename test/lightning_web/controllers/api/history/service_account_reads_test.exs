defmodule LightningWeb.API.History.ServiceAccountReadsTest do
  @moduledoc """
  HISTORY-07: the service account can read runs, work orders and log lines
  across projects, and must name a project.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  test "reads any project's runs, work orders and log lines once it names one",
       %{conn: conn} do
    {service_account, _account} = with_service_account(conn, ["projects:write"])

    # Projects the service account is no member of.
    project = insert(:project)
    run = insert_run(project)
    log_line = insert(:log_line, run: run)
    insert_run(insert(:project))

    assert service_account |> get("/api/runs", project_id: project.id) |> ids() ==
             [run.id]

    assert service_account
           |> get("/api/work_orders", project_id: project.id)
           |> ids() == [run.work_order_id]

    assert service_account
           |> get("/api/log_lines", project_id: project.id)
           |> ids() == [log_line.id]

    assert service_account |> get(~p"/api/projects/#{project}/runs") |> ids() ==
             [run.id]

    assert service_account
           |> get(~p"/api/projects/#{project}/work_orders")
           |> ids() == [run.work_order_id]

    assert %{"data" => %{"id" => run_id}} =
             service_account |> get("/api/runs/#{run.id}") |> json_response(200)

    assert run_id == run.id
  end

  test "must name a project", %{conn: conn} do
    {service_account, _account} = with_service_account(conn, ["projects:write"])

    for path <- ["/api/runs", "/api/work_orders", "/api/log_lines"] do
      service_account
      |> get(path)
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "project_id",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  test "hears 404 for a project that doesn't exist", %{conn: conn} do
    {service_account, _account} = with_service_account(conn, ["projects:write"])

    for path <- ["/api/runs", "/api/work_orders", "/api/log_lines"] do
      service_account
      |> get(path, project_id: Ecto.UUID.generate())
      |> assert_problem(404, :not_found)
    end
  end

  test "a token without the projects grant is refused", %{conn: conn} do
    {service_account, _account} = with_service_account(conn, ["users:read"])
    project = insert(:project)

    for path <- ["/api/runs", "/api/work_orders", "/api/log_lines"] do
      service_account
      |> get(path, project_id: project.id)
      |> assert_problem(403, :insufficient_scope)
    end
  end

  test "a project scheduled for deletion is refused", %{conn: conn} do
    {service_account, _account} = with_service_account(conn, ["projects:write"])
    project = insert(:project, scheduled_deletion: DateTime.utc_now())

    service_account
    |> get("/api/runs", project_id: project.id)
    |> assert_problem(409, :scheduled_for_deletion)
  end
end
