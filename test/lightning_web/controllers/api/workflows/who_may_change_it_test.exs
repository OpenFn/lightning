defmodule LightningWeb.API.Workflows.WhoMayChangeItTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiWorkflowsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Workflows.Workflow

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [editor, viewer, short_of_mfa, stranger] = insert_list(4, :user)

    project =
      insert(:project,
        allow_support_access: true,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :editor}]
      )

    {service_account, _account} = with_service_account(conn, ["projects:write"])

    %{
      conn: conn,
      project: project,
      mfa_project: mfa_project,
      own: insert(:simple_workflow, project: project),
      mfa_own: insert(:simple_workflow, project: mfa_project),
      elsewhere: insert(:simple_workflow),
      deleted:
        insert(:simple_workflow,
          project: project,
          deleted_at: DateTime.utc_now()
        ),
      editor: assign_bearer(conn, editor),
      viewer: assign_bearer(conn, viewer),
      short_of_mfa: assign_bearer(conn, short_of_mfa),
      stranger: assign_bearer(conn, stranger),
      superuser: assign_bearer(conn, insert(:user, role: :superuser)),
      service_account: service_account
    }
  end

  describe "who may reach it" do
    test "turning on or off and deleting: a refused caller gets 403 for every id, a permitted one 404 for a workflow the project hasn't got and 400 for a malformed id, and nothing changes",
         context do
      %{project: project, mfa_project: mfa_project, own: own} = context
      unknown = Ecto.UUID.generate()
      refused = {403, :forbidden, []}
      not_found = {404, :not_found, []}

      rows =
        for(
          caller <- [context.viewer, context.superuser],
          id <- [own.id, unknown, "not-a-uuid"],
          do: {caller, project.id, id, refused}
        ) ++
          for(
            id <- [own.id, unknown, "not-a-uuid", context.elsewhere.id],
            do: {context.stranger, project.id, id, refused}
          ) ++
          for(
            id <- [context.mfa_own.id, unknown, "not-a-uuid"],
            do: {context.short_of_mfa, mfa_project.id, id, refused}
          ) ++
          [
            {context.superuser, unknown, unknown, not_found},
            {context.superuser, "not-a-uuid", unknown,
             {400, :invalid_parameter,
              [not_a_uuid_entry(%{"path" => "project_id"})]}}
          ] ++
          for(
            caller <- [context.editor, context.service_account],
            {id, expected} <- [
              {"not-a-uuid",
               {400, :invalid_parameter, [not_a_uuid_entry(%{"path" => "id"})]}},
              {unknown, not_found},
              {context.elsewhere.id, not_found},
              {context.deleted.id, not_found}
            ],
            do: {caller, project.id, id, expected}
          )

      for {caller, pid, id, {status, code, entries}} <- rows,
          action <- [:enable, :disable, :delete] do
        caller
        |> change(action, pid, id)
        |> assert_problem(status, code, entries)
      end

      for workflow <- [own, context.mfa_own, context.elsewhere, context.deleted] do
        stored = Repo.preload(Repo.reload!(workflow), :triggers)
        assert stored.name == workflow.name
        assert stored.deleted_at == workflow.deleted_at
        assert [%{enabled: true}] = stored.triggers
      end
    end

    test "turning on or off and deleting: admins, editors, owners, support staff with no membership and the service account may",
         context do
      %{conn: conn, project: project} = context

      members =
        for role <- [:admin, :owner] do
          user = insert(:user)
          insert(:project_user, project: project, user: user, role: role)
          {role, assign_bearer(conn, user)}
        end

      callers =
        [editor: context.editor] ++
          members ++
          [
            support: assign_bearer(conn, insert(:user, support_user: true)),
            service_account: context.service_account
          ]

      for {who, caller} <- callers do
        workflow = insert(:simple_workflow, project: project)

        for {action, status} <- [disable: 200, enable: 200, delete: 204] do
          assert caller
                 |> change(action, project.id, workflow.id)
                 |> response(status),
                 "#{who} couldn't #{action}"
        end

        assert Repo.reload!(workflow).deleted_at, "#{who} didn't delete"
      end
    end

    test "creating: a refused caller gets 403 before the body is read, and nothing is inserted",
         context do
      %{project: project, mfa_project: mfa_project} = context
      unknown = Ecto.UUID.generate()

      rows =
        for(
          pid <- [project.id, unknown, "not-a-uuid"],
          do: {context.stranger, pid}
        ) ++
          [
            {context.viewer, project.id},
            {context.short_of_mfa, mfa_project.id},
            {context.superuser, project.id}
          ]

      for {caller, pid} <- rows,
          body <- [workflow_document(%{"name" => "created"}), [], %{}] do
        caller
        |> post(~p"/api/projects/#{pid}/workflows", Jason.encode!(body))
        |> assert_problem(403, :forbidden, [])
      end

      refute Repo.get_by(Workflow, name: "created")
    end

    test "creating: admins, editors, owners, support staff with no membership and the service account may",
         context do
      %{conn: conn, project: project} = context

      members =
        for role <- [:admin, :owner] do
          user = insert(:user)
          insert(:project_user, project: project, user: user, role: role)
          {role, assign_bearer(conn, user)}
        end

      callers =
        [editor: context.editor] ++
          members ++
          [
            support: assign_bearer(conn, insert(:user, support_user: true)),
            service_account: context.service_account
          ]

      for {who, caller} <- callers do
        %{"data" => %{"id" => id}} =
          body = workflow_document(%{"name" => "#{who}"})

        assert caller
               |> post(
                 ~p"/api/projects/#{project}/workflows",
                 Jason.encode!(body)
               )
               |> json_response(201),
               "#{who} couldn't create"

        assert Repo.get(Workflow, id).name == "#{who}"
      end
    end
  end

  defp change(conn, :delete, pid, id),
    do: delete(conn, ~p"/api/projects/#{pid}/workflows/#{id}")

  defp change(conn, action, pid, id),
    do: post(conn, ~p"/api/projects/#{pid}/workflows/#{id}/#{action}")
end
