defmodule LightningWeb.API.ChannelRequestJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  @fields ~w(channel_id request_id state started_at completed_at)a

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  defp resource(_conn, request) do
    event = primary_event(request.channel_events)

    %{
      type: "channel_requests",
      id: request.id,
      attributes:
        request
        |> Map.take(@fields)
        |> Map.merge(%{
          path: event && event.request_path,
          error_message: event && event.error_message
        }),
      relationships: %{},
      links: %{
        self: "#{LightningWeb.Endpoint.url()}/api/channel_requests/#{request.id}"
      }
    }
  end

  # The destination's response when there is one, else the error, as the
  # channel request page reads it.
  defp primary_event(events) when is_list(events) do
    Enum.find(events, &(&1.type == :destination_response)) ||
      Enum.find(events, &(&1.type == :error))
  end

  defp primary_event(_not_loaded), do: nil
end
