defmodule LightningWeb.API.ChannelRequestJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(channel_id request_id state started_at completed_at)a

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  # `path` and `error_message` come from the request's `destination_response`
  # or `error` event, the first of them, as the History page reads them.
  defp resource(conn, request) do
    event = List.first(request.channel_events || [])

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
      links: %{self: Routes.url(conn) <> "/api/channel_requests/#{request.id}"}
    }
  end
end
