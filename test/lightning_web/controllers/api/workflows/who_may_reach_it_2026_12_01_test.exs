defmodule LightningWeb.API.Workflows.WhoMayReachItSince20261201Test do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  # Every request here is for the 2026-12-01 version.
  setup %{conn: conn},
    do: %{conn: put_req_header(conn, "lightning-api-version", "2026-12-01")}

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")

    members =
      for role <- [:viewer, :editor, :admin, :owner], do: {role, insert(:user)}

    [short_of_mfa, stranger] = insert_list(2, :user)

    project =
      insert(:project,
        project_users:
          for({role, user} <- members, do: %{user: user, role: role})
      )

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :owner}]
      )

    {service_account, _account} = with_service_account(conn, ["projects:write"])

    %{
      conn: conn,
      project: project,
      mfa_project: mfa_project,
      workflow: insert(:simple_workflow, project: project),
      members:
        for({role, user} <- members, do: {role, assign_bearer(conn, user)}),
      short_of_mfa: assign_bearer(conn, short_of_mfa),
      stranger: assign_bearer(conn, stranger),
      superuser: assign_bearer(conn, insert(:user, role: :superuser)),
      service_account: service_account
    }
  end

  describe "who may reach it" do
    test "listing: any member and the service account see the project's workflows, with their stats and last work order",
         context do
      callers = context.members ++ [{:service_account, context.service_account}]

      for {who, caller} <- callers do
        response =
          caller
          |> get(
            ~p"/api/projects/#{context.project}/workflows?include=stats,last_work_order"
          )
          |> json_response(200)

        assert [%{"id" => id, "relationships" => relationships}] =
                 response["data"],
               "#{who} was refused"

        assert id == context.workflow.id

        assert Map.keys(relationships) ==
                 ["last_work_order", "project", "stats"],
               "#{who} didn't get every include"
      end
    end

    test "listing: a refused caller gets 403 for every project id, a superuser or the service account 404 for an unknown one and 400 for a malformed one, a member 409 for a project scheduled for deletion",
         context do
      %{project: project, mfa_project: mfa_project} = context
      unknown = Ecto.UUID.generate()
      refused = {403, :forbidden, []}
      owner = insert(:user)

      doomed =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: owner, role: :owner}]
        )

      member_of_doomed = assign_bearer(context.conn, owner)

      rows =
        for(
          pid <- [project.id, unknown, "not-a-uuid"],
          do: {context.stranger, pid, refused}
        ) ++
          for(
            pid <- [mfa_project.id, unknown, "not-a-uuid"],
            do: {context.short_of_mfa, pid, refused}
          ) ++
          [
            {context.superuser, project.id, refused},
            {member_of_doomed, doomed.id, {409, :scheduled_for_deletion, []}}
          ] ++
          for(
            caller <- [context.superuser, context.service_account],
            row <- [
              {unknown, {404, :not_found, []}},
              {"not-a-uuid",
               {400, :invalid_parameter,
                [not_a_uuid_entry(%{"path" => "project_id"})]}}
            ],
            do: Tuple.insert_at(row, 0, caller)
          )

      for {caller, pid, {status, code, entries}} <- rows do
        caller
        |> get(~p"/api/projects/#{pid}/workflows")
        |> assert_problem(status, code, entries)
      end
    end
  end
end
