defmodule LightningWeb.API.ChannelsHelpers do
  @moduledoc """
  Setup the `/api/v3` channel route tests share: a project with one member of
  each role, and bearer conns for them and for callers with no standing.
  """
  import Lightning.Factories
  import LightningWeb.ConnHelpers
  import Lightning.ServiceAccountHelpers

  def channel_callers(conn) do
    conn = Plug.Conn.put_req_header(conn, "accept", "application/json")

    members =
      for role <- [:viewer, :editor, :admin, :owner], do: {role, insert(:user)}

    project =
      insert(:project,
        project_users:
          for({role, user} <- members, do: %{user: user, role: role})
      )

    short_of_mfa = insert(:user)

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
      users: Map.new(members),
      members:
        Map.new(members, fn {role, user} -> {role, assign_bearer(conn, user)} end),
      short_of_mfa: assign_bearer(conn, short_of_mfa),
      stranger: assign_bearer(conn, insert(:user)),
      superuser: assign_bearer(conn, insert(:user, role: :superuser)),
      service_account: service_account
    }
  end

  @doc "A channel resource document for a `PUT`."
  def channel_document(attributes, id \\ nil) do
    data = %{"type" => "channels", "attributes" => attributes}
    %{"data" => if(id, do: Map.put(data, "id", id), else: data)}
  end
end
