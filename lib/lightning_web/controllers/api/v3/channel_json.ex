defmodule LightningWeb.API.V3.ChannelJSON do
  @moduledoc """
  The v3 channels view. A channel is a `channels` resource object linked at
  its `/api/v3` URL, with the `url` clients send requests to. The list's
  `meta` carries the page's numbers and the whole project's totals.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  def render("index.json", %{page: page, totals: totals, conn: conn}) do
    %{
      data: Enum.map(page.entries, &channel(conn, &1)),
      meta:
        page
        |> page_meta()
        |> Map.merge(%{
          total_channels: totals.total_channels,
          total_requests: totals.total_requests
        }),
      links: pagination_links(conn, page, %{})
    }
  end

  def render("show.json", %{entry: entry, conn: conn}),
    do: %{
      data: channel(conn, entry),
      links: %{self: channel_url(conn, entry.channel)}
    }

  @doc "A `channels` resource object for an entry of the channels context."
  def channel(conn, %{channel: channel} = entry) do
    %{
      type: "channels",
      id: channel.id,
      attributes: %{
        name: channel.name,
        destination_url: channel.destination_url,
        enabled: channel.enabled,
        lock_version: channel.lock_version,
        url: self_url_base(conn) <> "/channels/#{channel.id}",
        client_auth_method_ids:
          channel.client_auth_methods
          |> Enum.map(& &1.webhook_auth_method_id)
          |> Enum.sort(),
        destination_credential_id: destination_credential_id(channel),
        request_count: entry.request_count,
        last_activity: entry.last_activity,
        inserted_at: channel.inserted_at,
        updated_at: channel.updated_at
      },
      relationships: %{},
      links: %{self: channel_url(conn, channel)}
    }
  end

  # The proxy is a plug in front of the router, so it has no verified route.
  defp self_url_base(conn), do: LightningWeb.Router.Helpers.url(conn)

  defp destination_credential_id(%{destination_auth_method: nil}), do: nil

  defp destination_credential_id(%{destination_auth_method: method}),
    do: method.project_credential.credential_id

  defp channel_url(conn, channel),
    do:
      url(
        conn,
        ~p"/api/v3/projects/#{channel.project_id}/channels/#{channel.id}"
      )
end
