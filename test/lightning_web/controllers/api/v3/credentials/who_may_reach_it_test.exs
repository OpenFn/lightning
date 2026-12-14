defmodule LightningWeb.API.V3.Credentials.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers, only: [with_pat: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")

    [owner, short_of_mfa, stranger] = insert_list(3, :user)
    support = insert(:user, support_user: true)

    members =
      for role <- [:viewer, :editor, :admin, :owner], do: {role, insert(:user)}

    project =
      insert(:project,
        project_users:
          for({role, user} <- members, do: %{user: user, role: role})
      )

    supported = insert(:project, allow_support_access: true)
    unsupported = insert(:project, allow_support_access: false)

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :owner}]
      )

    # The owner is in none of the projects, so only ownership lets them in.
    credential =
      insert(:credential,
        user: owner,
        project_credentials: [
          %{project_id: project.id},
          %{project_id: supported.id},
          %{project_id: mfa_project.id}
        ]
      )

    unsupported_credential =
      insert(:credential, project_credentials: [%{project_id: unsupported.id}])

    {service_account, _account} =
      with_service_account(conn, ["credentials:write"])

    %{
      conn: conn,
      project: project,
      unsupported: unsupported,
      mfa_project: mfa_project,
      credential: credential,
      unsupported_credential: unsupported_credential,
      owner: with_pat(conn, owner),
      support: with_pat(conn, support),
      short_of_mfa: with_pat(conn, short_of_mfa),
      stranger: with_pat(conn, stranger),
      superuser: with_pat(conn, insert(:user, role: :superuser)),
      service_account: service_account
    }
  end

  describe "who may read one" do
    test "anyone else gets the same 403 for it, an unknown id and a malformed one; the service account hears 404 and 400",
         context do
      unknown = Ecto.UUID.generate()
      three_ids = &[&1, unknown, "not-a-uuid"]

      rows =
        for(
          {caller, credential} <- [
            {context.stranger, context.credential},
            {context.superuser, context.credential},
            {context.short_of_mfa, context.credential},
            {context.support, context.unsupported_credential}
          ],
          id <- three_ids.(credential.id),
          do: {caller, id, {403, :forbidden, []}}
        ) ++
          [
            {context.service_account, unknown, {404, :not_found, []}},
            {context.service_account, "not-a-uuid",
             {400, :invalid_parameter, [not_a_uuid_entry(%{"path" => "id"})]}}
          ]

      for {caller, id, {status, code, entries}} <- rows do
        caller
        |> get(~p"/api/v3/credentials/#{id}")
        |> assert_problem(status, code, entries)
      end
    end
  end

  describe "who may list a project's" do
    test "anyone else gets the same 403 for any project id; a superuser or the service account hears 404 and 400, a member 409 for a project scheduled for deletion",
         context do
      unknown = Ecto.UUID.generate()
      three_ids = &[&1, unknown, "not-a-uuid"]
      refused = {403, :forbidden, []}
      doomed_owner = insert(:user)

      doomed =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: doomed_owner, role: :owner}]
        )

      rows =
        for(
          {caller, project} <- [
            {context.stranger, context.project},
            {context.owner, context.project},
            {context.short_of_mfa, context.mfa_project},
            {context.support, context.unsupported}
          ],
          id <- three_ids.(project.id),
          do: {caller, id, refused}
        ) ++
          [
            {context.superuser, context.project.id, refused},
            {with_pat(context.conn, doomed_owner), doomed.id,
             {409, :scheduled_for_deletion, []}}
          ] ++
          for(
            caller <- [context.superuser, context.service_account],
            {id, answer} <- [
              {unknown, {404, :not_found, []}},
              {"not-a-uuid",
               {400, :invalid_parameter,
                [not_a_uuid_entry(%{"path" => "project_id"})]}}
            ],
            do: {caller, id, answer}
          )

      for {caller, id, {status, code, entries}} <- rows do
        caller
        |> get(~p"/api/v3/projects/#{id}/credentials")
        |> assert_problem(status, code, entries)
      end
    end
  end

  describe "who may list their own" do
    test "the service account may not, since it owns no credentials, even naming a project in the query",
         context do
      for query <- [%{}, %{project_id: context.project.id}] do
        context.service_account
        |> get(~p"/api/v3/credentials?#{query}")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
