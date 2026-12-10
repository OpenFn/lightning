defmodule LightningWeb.ExperimentChecks.History.History07Test do
  @moduledoc """
  HISTORY-07: Service account can read runs, work orders and log lines across
  projects.

  Frozen black-box checks, written from the API spec only.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_run: 3]
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  @kinds ~w(runs work_orders log_lines)

  defp api(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(api(conn), user), user}
  end

  # One run, its work order and one log line in `project`.
  defp history_in(project) do
    run = insert_run(project, [state: :failed], state: :failed)
    log_line = insert(:log_line, run: run)

    %{
      "runs" => run.id,
      "work_orders" => run.work_order_id,
      "log_lines" => log_line.id
    }
  end

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  setup %{conn: conn} do
    {service_account, _account} =
      with_service_account(api(conn), ["projects:write"])

    project_a = insert(:project)
    project_b = insert(:project)

    %{
      conn: conn,
      service_account: service_account,
      project_a: project_a,
      project_b: project_b,
      a: history_in(project_a),
      b: history_in(project_b)
    }
  end

  @tag story: "HISTORY-07", story_line: "story"
  test "HISTORY-07 story the service account reads runs, work orders and log lines across projects",
       %{service_account: sa} = ctx do
    for {project, expected} <- [{ctx.project_a, ctx.a}, {ctx.project_b, ctx.b}],
        kind <- @kinds do
      conn = get(sa, "/api/#{kind}?project_id=#{project.id}")
      assert ids(conn) == [expected[kind]], "#{kind} of #{project.name}"

      for entry <- json_response(conn, 200)["data"] do
        assert entry["type"] == kind
      end
    end

    for {project, expected} <- [{ctx.project_a, ctx.a}, {ctx.project_b, ctx.b}],
        kind <- ~w(runs work_orders) do
      assert ids(get(sa, "/api/projects/#{project.id}/#{kind}")) == [
               expected[kind]
             ]
    end
  end

  @tag story: "HISTORY-07", story_line: "req:1"
  test "HISTORY-07 req:1 the service account must name a project",
       %{service_account: sa} do
    required = %{
      "parameter" => "project_id",
      "code" => "required",
      "detail" => "can't be blank"
    }

    for kind <- @kinds do
      sa
      |> get("/api/#{kind}")
      |> assert_problem(400, :invalid_parameter, [required])
    end
  end

  @tag story: "HISTORY-07", story_line: "cross:role.none"
  test "HISTORY-07 cross:role.none a person who is not a collaborator is refused",
       %{conn: conn, project_a: project} do
    stranger = assign_bearer(api(conn), insert(:user))

    for kind <- @kinds do
      stranger
      |> get("/api/#{kind}?project_id=#{project.id}")
      |> assert_problem(403, :forbidden)
    end
  end

  @tag story: "HISTORY-07", story_line: "cross:auth.mfa_missing"
  test "HISTORY-07 cross:auth.mfa_missing a member without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    history_in(guarded)
    {viewer, _} = member(conn, guarded, :viewer)

    for kind <- @kinds do
      viewer
      |> get("/api/#{kind}?project_id=#{guarded.id}")
      |> assert_problem(403, :forbidden)
    end
  end

  @tag story: "HISTORY-07", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-07 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{service_account: sa} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    history_in(doomed)

    for kind <- ~w(runs work_orders) do
      sa
      |> get("/api/projects/#{doomed.id}/#{kind}")
      |> assert_problem(409, :scheduled_for_deletion)
    end
  end

  @tag story: "HISTORY-07", story_line: "cross:auth.missing_grant"
  test "HISTORY-07 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn, project_a: project} do
    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write", "collections:write"])

    @kinds
    |> Enum.map(&get(token_conn, "/api/#{&1}?project_id=#{project.id}"))
    |> assert_refused_for_scope("projects:write")
  end
end
