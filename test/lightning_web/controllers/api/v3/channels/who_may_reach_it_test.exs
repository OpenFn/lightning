defmodule LightningWeb.API.V3.Channels.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn}, do: channel_callers(conn)

  @body channel_document(%{
          "name" => "n",
          "destination_url" => "https://x.example.org"
        })

  defp call(caller, :show, project_id, id),
    do: get(caller, "/api/v3/projects/#{project_id}/channels/#{id}")

  defp call(caller, :update, project_id, id),
    do: put(caller, "/api/v3/projects/#{project_id}/channels/#{id}", @body)

  defp call(caller, :delete, project_id, id),
    do: delete(caller, "/api/v3/projects/#{project_id}/channels/#{id}")

  @refused {403, :forbidden, []}

  test "who may reach a channel: the same 403 for an existing, unknown or malformed id to anyone the rule refuses; 404 and 400 to a permitted caller",
       context do
    %{project: project, mfa_project: mfa_project, members: members} = context
    channel = insert(:channel, project: project)
    mfa_channel = insert(:channel, project: mfa_project)
    ids = fn existing -> [existing.id, Ecto.UUID.generate(), "not-a-uuid"] end

    refused_everywhere =
      for caller <- [context.stranger, context.superuser],
          action <- [:show, :update, :delete],
          id <- ids.(channel),
          do: {caller, action, project.id, id, @refused}

    short_of_mfa =
      for action <- [:show, :update, :delete],
          id <- ids.(mfa_channel),
          do: {context.short_of_mfa, action, mfa_project.id, id, @refused}

    viewer_writes =
      for action <- [:update, :delete],
          id <- ids.(channel),
          do: {members.viewer, action, project.id, id, @refused}

    malformed = {400, :invalid_parameter, [not_a_uuid_entry(%{"path" => "id"})]}

    permitted =
      [
        {members.viewer, :show, project.id, Ecto.UUID.generate(),
         {404, :not_found, []}},
        {members.viewer, :show, project.id, "not-a-uuid", malformed},
        {members.editor, :delete, project.id, Ecto.UUID.generate(),
         {404, :not_found, []}},
        {members.editor, :delete, project.id, "not-a-uuid", malformed},
        {members.editor, :update, project.id, "not-a-uuid", malformed},
        {context.service_account, :show, project.id, Ecto.UUID.generate(),
         {404, :not_found, []}},
        {context.service_account, :delete, project.id, "not-a-uuid", malformed}
      ]

    for {caller, action, project_id, id, {status, code, entries}} <-
          refused_everywhere ++ short_of_mfa ++ viewer_writes ++ permitted do
      caller
      |> call(action, project_id, id)
      |> assert_problem(status, code, entries)
    end
  end

  test "a project scheduled for deletion answers 409 to its members, whether or not the channel exists",
       %{conn: conn} do
    owner = insert(:user)

    doomed =
      insert(:project,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: owner, role: :owner}]
      )

    channel = insert(:channel, project: doomed)
    caller = assign_bearer(conn, owner)

    for action <- [:show, :update, :delete],
        id <- [channel.id, Ecto.UUID.generate()] do
      caller
      |> call(action, doomed.id, id)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    caller
    |> get(~p"/api/v3/projects/#{doomed}/channel_requests")
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  test "a token without the projects grant is refused before anything is looked up",
       %{conn: conn, project: project} do
    {caller, _account} = with_service_account(conn, ["users:read"])
    channel = insert(:channel, project: project)

    conns =
      [
        get(caller, ~p"/api/v3/projects/#{project}/channels"),
        get(caller, ~p"/api/v3/projects/#{project}/channel_requests"),
        get(caller, ~p"/api/v3/channel_requests/#{Ecto.UUID.generate()}")
      ] ++
        for(
          action <- [:show, :update, :delete],
          do: call(caller, action, project.id, channel.id)
        )

    assert_refused_for_scope(conns, "projects:write")
  end

  test "listing: anyone without standing hears 403, whether or not the project exists",
       %{
         project: project,
         stranger: stranger,
         short_of_mfa: short_of_mfa,
         mfa_project: mfa_project
       } do
    for {caller, pid} <- [
          {stranger, project.id},
          {stranger, Ecto.UUID.generate()},
          {short_of_mfa, mfa_project.id}
        ],
        path <- ["channels", "channel_requests"] do
      caller
      |> get("/api/v3/projects/#{pid}/#{path}")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
