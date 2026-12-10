defmodule LightningWeb.API.History.ServiceAccountReadsTest do
  @moduledoc """
  HISTORY-07: Service account can read runs, work orders and log lines across
  projects. It must name a project.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    {service_account, _account} = with_service_account(conn, ["projects:write"])
    {:ok, conn: service_account}
  end

  test "reads any project's work orders, runs and log lines once it names the project",
       %{conn: conn} do
    project = insert(:project)
    run = insert_run(project)
    insert(:log_line, run: run)

    for kind <- ~w(work_orders runs log_lines) do
      body =
        conn
        |> get("/api/#{kind}?project_id=#{project.id}")
        |> json_response(200)

      assert length(body["data"]) == 1, kind
    end

    for kind <- ~w(work_orders runs) do
      assert conn
             |> get("/api/projects/#{project.id}/#{kind}")
             |> json_response(200)
             |> Map.fetch!("data")
             |> length() == 1
    end
  end

  test "without a project it is 400 invalid_parameter, required", %{conn: conn} do
    for kind <- ~w(work_orders runs log_lines) do
      conn
      |> get("/api/#{kind}")
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "project_id",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  test "a token without projects:write is 403 insufficient_scope", %{conn: conn} do
    {conn, _account} = with_service_account(conn, ["credentials:write"])

    conn
    |> get("/api/runs?project_id=#{Ecto.UUID.generate()}")
    |> assert_problem(403, :insufficient_scope)
  end
end
