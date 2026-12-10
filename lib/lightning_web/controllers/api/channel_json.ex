defmodule LightningWeb.API.ChannelJSON do
  @moduledoc """
  The channels view: each channel as a `channels` resource object, with the
  URL clients send requests to, its client auth method ids, its destination
  credential id and its request stats.
  """
  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(name destination_url enabled lock_version inserted_at updated_at)a

  def render("index.json", %{
        page: page,
        stats: stats,
        filters: filters,
        conn: conn
      }) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta:
        Map.merge(page_meta(page), %{
          total_channels: stats.total_channels,
          total_requests: stats.total_requests
        }),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{entry: entry, conn: conn}) do
    %{
      data: resource(conn, entry),
      included: [],
      links: %{self: channel_url(conn, entry.channel)}
    }
  end

  defp resource(conn, %{channel: channel} = entry) do
    %{
      type: "channels",
      id: channel.id,
      attributes:
        channel
        |> Map.take(@fields)
        |> Map.merge(%{
          url: LightningWeb.Endpoint.url() <> "/channels/#{channel.id}",
          client_auth_method_ids:
            Enum.map(channel.client_auth_methods, & &1.webhook_auth_method_id),
          destination_credential_id: destination_credential_id(channel),
          request_count: entry.request_count,
          last_activity: entry.last_activity
        }),
      relationships: %{},
      links: %{self: channel_url(conn, channel)}
    }
  end

  defp destination_credential_id(%{
         destination_auth_method: %{project_credential: %{credential_id: id}}
       }),
       do: id

  defp destination_credential_id(_channel), do: nil

  defp channel_url(conn, channel),
    do: Routes.api_channel_url(conn, :show, channel.project_id, channel.id)
end
