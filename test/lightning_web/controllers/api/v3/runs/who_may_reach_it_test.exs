defmodule LightningWeb.API.V3.Runs.WhoMayReachItTest do
  @moduledoc """
  Who may run, cancel, retry and inspect runs and name dataclips on
  `/api/v3`: project members by role, a member short of the project's MFA, a
  member of a project scheduled for deletion, a token without the grant, and
  the service account.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    user = insert(:user)

    project = insert(:project, project_users: [%{user: user, role: :owner}])

    %{conn: conn, user: user, project: project}
    |> Map.merge(fixtures(project))
  end

  defp fixtures(project) do
    workflow = insert(:simple_workflow, project: project) |> with_snapshot()
    [job] = workflow.jobs
    dataclip = insert(:dataclip, project: project)
    work_order = insert(:workorder, workflow: workflow, dataclip: dataclip)

    run =
      insert(:run,
        work_order: work_order,
        dataclip: dataclip,
        starting_job: job,
        state: :available
      )

    step = insert(:step, job: job, input_dataclip: dataclip, runs: [run])

    %{workflow: workflow, job: job, dataclip: dataclip, run: run, step: step}
  end

  # Every route the RUN stories add, with a body that would succeed.
  defp requests(c) do
    [
      {:post,
       "/api/v3/projects/#{c.project.id}/workflows/#{c.workflow.id}/work_orders",
       %{
         "data" => %{
           "type" => "work_orders",
           "attributes" => %{"job_id" => c.job.id}
         }
       }},
      {:get, "/api/v3/runs/#{c.run.id}", nil},
      {:get, "/api/v3/runs/#{c.run.id}/steps", nil},
      {:patch, "/api/v3/runs/#{c.run.id}",
       %{
         "data" => %{
           "type" => "runs",
           "id" => c.run.id,
           "attributes" => %{"state" => "cancelled"}
         }
       }},
      {:post, "/api/v3/runs/#{c.run.id}/retries",
       %{
         "data" => %{"type" => "runs", "attributes" => %{"step_id" => c.step.id}}
       }},
      {:get, "/api/v3/dataclips/#{c.dataclip.id}", nil},
      {:patch, "/api/v3/dataclips/#{c.dataclip.id}",
       %{
         "data" => %{
           "type" => "dataclips",
           "id" => c.dataclip.id,
           "attributes" => %{"name" => "n"}
         }
       }}
    ]
  end

  defp send_request(conn, {verb, path, body}),
    do: dispatch(conn, LightningWeb.Endpoint, verb, path, body)

  test "a member short of the project's MFA is refused every route", c do
    c.project
    |> Ecto.Changeset.change(requires_mfa: true)
    |> Lightning.Repo.update!()

    caller = assign_bearer(c.conn, c.user)

    for request <- requests(c) do
      caller |> send_request(request) |> assert_problem(403, :forbidden, [])
    end
  end

  test "a project scheduled for deletion answers 409 on every route", c do
    c.project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Lightning.Repo.update!()

    caller = assign_bearer(c.conn, c.user)

    for request <- requests(c) do
      caller
      |> send_request(request)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  test "a service account token without projects:write is refused for the scope",
       c do
    {caller, _account} = with_service_account(c.conn, ["users:read"])

    for request <- requests(c) do
      conn = send_request(caller, request)

      assert %{"code" => "insufficient_scope", "scope" => "projects:write"} =
               json_response(conn, 403)
    end
  end

  test "the service account may read, but not run, cancel, retry or name", c do
    {caller, _account} = with_service_account(c.conn, ["projects:write"])

    for {verb, _path, _body} = request <- requests(c) do
      conn = send_request(caller, request)

      if verb == :get,
        do: assert(conn.status == 200),
        else: assert_problem(conn, 403, :forbidden, [])
    end
  end

  test "an editor may do everything, a viewer only read", c do
    for {role, writes} <- [editor: 201, viewer: 403] do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: role}])
      caller = assign_bearer(c.conn, user)
      fixtures = Map.merge(%{project: project}, fixtures(project))

      for {verb, _path, _body} = request <- requests(fixtures) do
        conn = send_request(caller, request)

        expected =
          cond do
            verb == :get -> 200
            role == :viewer -> 403
            verb == :patch -> 200
            true -> writes
          end

        assert conn.status == expected,
               "#{role} #{verb} #{elem(request, 1)}: #{conn.status}"
      end
    end
  end
end
