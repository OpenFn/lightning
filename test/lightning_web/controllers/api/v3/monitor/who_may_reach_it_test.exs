defmodule LightningWeb.API.V3.Monitor.WhoMayReachItTest do
  @moduledoc """
  Who may read a project's health on /api/v3 (MONITOR-01, -02, -03), asked of
  every route at once, since they share one rule: any project member, viewers
  included, a support user where the project allows it, and the service
  account with `projects:write`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")

    members =
      for role <- [:viewer, :editor, :admin, :owner], do: {role, insert(:user)}

    [short_of_mfa, stranger, doomed_owner] = insert_list(3, :user)
    support_user = insert(:user, support_user: true)

    project =
      insert(:project,
        allow_support_access: true,
        project_users:
          for({role, user} <- members, do: %{user: user, role: role})
      )

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :owner}]
      )

    doomed =
      insert(:project,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: doomed_owner, role: :owner}]
      )

    {service_account, account} = with_service_account(conn, ["projects:write"])

    %{
      conn: conn,
      account: account,
      project: project,
      workflow: insert(:simple_workflow, project: project),
      mfa_project: mfa_project,
      mfa_workflow: insert(:simple_workflow, project: mfa_project),
      doomed: doomed,
      doomed_workflow: insert(:simple_workflow, project: doomed),
      members:
        for({role, user} <- members, do: {role, assign_bearer(conn, user)}),
      support: assign_bearer(conn, support_user),
      short_of_mfa: assign_bearer(conn, short_of_mfa),
      stranger: assign_bearer(conn, stranger),
      doomed_owner: assign_bearer(conn, doomed_owner),
      superuser: assign_bearer(conn, insert(:user, role: :superuser)),
      service_account: service_account
    }
  end

  # Every MONITOR route, as a function of the project and workflow ids.
  defp routes do
    [
      fn p, _w -> ~p"/api/v3/projects/#{p}/health/runs" end,
      fn p, w -> ~p"/api/v3/projects/#{p}/workflows/#{w}/health/outcomes" end,
      fn p, w -> ~p"/api/v3/projects/#{p}/workflows/#{w}/health/failures" end,
      fn p, w -> ~p"/api/v3/projects/#{p}/workflows/#{w}/health/runs" end,
      fn p, w -> ~p"/api/v3/projects/#{p}/workflows/#{w}/health/steps" end,
      fn p, _w -> ~p"/api/v3/projects/#{p}/workflows?include=stats" end
    ]
  end

  test "every member, a support user and the service account are served",
       context do
    callers =
      context.members ++
        [support: context.support, service_account: context.service_account]

    for {who, caller} <- callers, route <- routes() do
      path = route.(context.project.id, context.workflow.id)

      assert caller |> get(path) |> json_response(200),
             "#{who} was refused #{path}"
    end
  end

  test "a stranger, a superuser who isn't a member, and a member short of MFA hear 403",
       context do
    rows =
      [{context.superuser, context.project.id, context.workflow.id}] ++
        for project_id <- [
              context.project.id,
              Ecto.UUID.generate(),
              "not-a-uuid"
            ],
            do: {context.stranger, project_id, context.workflow.id}

    rows =
      rows ++
        for project_id <- [
              context.mfa_project.id,
              Ecto.UUID.generate(),
              "not-a-uuid"
            ],
            do: {context.short_of_mfa, project_id, context.mfa_workflow.id}

    for {caller, project_id, workflow_id} <- rows, route <- routes() do
      caller
      |> get(route.(project_id, workflow_id))
      |> assert_problem(403, :forbidden, [])
    end
  end

  test "a superuser or the service account hears 404 for an unknown project and 400 for a malformed one",
       context do
    for caller <- [context.superuser, context.service_account],
        route <- routes() do
      caller
      |> get(route.(Ecto.UUID.generate(), context.workflow.id))
      |> assert_problem(404, :not_found, [])

      caller
      |> get(route.("not-a-uuid", context.workflow.id))
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "project_id"})
      ])
    end
  end

  test "a project scheduled for deletion answers 409", context do
    for route <- routes() do
      context.doomed_owner
      |> get(route.(context.doomed.id, context.doomed_workflow.id))
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  test "a token without projects:write hears 403 insufficient_scope, before the project is looked at",
       context do
    caller = with_scopes(context.conn, context.account, ["credentials:write"])

    for route <- routes(),
        project_id <- [context.project.id, Ecto.UUID.generate()] do
      body =
        caller
        |> get(route.(project_id, context.workflow.id))
        |> assert_problem(403, :insufficient_scope, [])

      assert body["scope"] == "projects:write"
    end
  end

  test "a missing workflow is 404 to a member, and to the service account",
       context do
    unknown = Ecto.UUID.generate()
    [{:viewer, viewer} | _] = context.members

    deleted =
      insert(:simple_workflow,
        project: context.project,
        deleted_at: DateTime.utc_now()
      )

    workflow_routes = routes() |> Enum.slice(1, 4)

    for caller <- [viewer, context.service_account],
        workflow_id <- [unknown, deleted.id],
        route <- workflow_routes do
      caller
      |> get(route.(context.project.id, workflow_id))
      |> assert_problem(404, :not_found, [])
    end
  end

  test "a malformed workflow id is 400 to a member", context do
    [{:viewer, viewer} | _] = context.members

    for route <- routes() |> Enum.slice(1, 4) do
      viewer
      |> get(route.(context.project.id, "not-a-uuid"))
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "workflow_id"})
      ])
    end
  end

  test "a workflow in another project counts as missing", context do
    [{:viewer, viewer} | _] = context.members
    elsewhere = insert(:simple_workflow)

    for route <- routes() |> Enum.slice(1, 4) do
      viewer
      |> get(route.(context.project.id, elsewhere.id))
      |> assert_problem(404, :not_found, [])
    end
  end
end
