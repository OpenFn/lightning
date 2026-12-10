defmodule LightningWeb.API.ChannelRequestJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource/1),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  defp resource(request) do
    event =
      Enum.find(request.channel_events, &(&1.type == :destination_response)) ||
        Enum.find(request.channel_events, &(&1.type == :error))

    %{
      type: "channel_requests",
      id: request.id,
      attributes: %{
        channel_id: request.channel_id,
        request_id: request.request_id,
        state: request.state,
        path: event && event.request_path,
        error_message: event && event.error_message,
        started_at: request.started_at,
        completed_at: request.completed_at
      },
      relationships: %{},
      links: %{}
    }
  end
end
