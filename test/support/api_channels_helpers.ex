defmodule LightningWeb.API.ChannelsHelpers do
  @moduledoc """
  Builders the channel API test files share.
  """
  import Lightning.Factories
  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint LightningWeb.Endpoint

  @doc "A project with one member of each role, and those users."
  def project_with_members do
    users = Map.new([:owner, :admin, :editor, :viewer], &{&1, insert(:user)})

    project =
      insert(:project,
        project_users:
          Enum.map(users, fn {role, user} ->
            build(:project_user, user: user, role: role)
          end)
      )

    {project, users}
  end

  def as(conn, user) do
    conn
    |> put_req_header("accept", "application/json")
    |> LightningWeb.ConnHelpers.assign_bearer(user)
  end

  def put_channel(conn, project_id, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put("/api/projects/#{project_id}/channels/#{id}", Jason.encode!(body))
  end

  @doc "A request recorded for `channel`, with the snapshot it ran under."
  def channel_request(channel, attrs \\ []) do
    {:ok, snapshot} = Lightning.Channels.get_or_create_current_snapshot(channel)

    insert(
      :channel_request,
      [channel: channel, channel_snapshot: snapshot] ++ attrs
    )
  end

  @doc "A channel in `project` with a client auth method and a destination."
  def full_channel(project) do
    wam = insert(:webhook_auth_method, project: project)
    credential = insert(:credential, user: insert(:user))

    project_credential =
      insert(:project_credential, project: project, credential: credential)

    channel =
      insert(:channel,
        project: project,
        channel_auth_methods: [
          build(:channel_auth_method, role: :client, webhook_auth_method: wam),
          build(:channel_auth_method,
            role: :destination,
            webhook_auth_method: nil,
            project_credential: project_credential
          )
        ]
      )

    %{channel: channel, wam: wam, credential: credential}
  end
end
