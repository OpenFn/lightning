defmodule LightningWeb.API.ChannelsHelpers do
  @moduledoc """
  Builders the channel API test files share.
  """
  import Lightning.Factories
  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint LightningWeb.Endpoint

  @doc "A project with `user` as a member holding `role`, and a bearer conn."
  def member_conn(conn, role) do
    user = insert(:user)
    project = insert(:project, project_users: [%{user: user, role: role}])

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> LightningWeb.ConnHelpers.assign_bearer(user)

    %{conn: conn, user: user, project: project}
  end

  def put_channel(conn, project_id, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put("/api/projects/#{project_id}/channels/#{id}", Jason.encode!(body))
  end

  @doc "A credential linked to the project, as `{credential, project_credential}`."
  def linked_credential(project) do
    credential = insert(:credential, user: insert(:user))

    project_credential =
      insert(:project_credential, project: project, credential: credential)

    {credential, project_credential}
  end

  @doc "A request recorded for `channel`, with the snapshot it used."
  def log_request(channel, attrs \\ []) do
    snapshot =
      insert(:channel_snapshot,
        channel: channel,
        name: channel.name,
        destination_url: channel.destination_url,
        lock_version: System.unique_integer([:positive])
      )

    insert(
      :channel_request,
      [channel: channel, channel_snapshot: snapshot] ++ Enum.to_list(attrs)
    )
  end
end
