defmodule LightningWeb.API.V3.ChannelRequestJSON do
  @moduledoc """
  The v3 channel requests view. A list entry carries the request's outcome
  and, from its destination response or error, its path and error. The
  single request adds who called, how they authenticated, the channel as it
  was, the request and response, the error's category and the timing.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias LightningWeb.ChannelRequestLive.Helpers

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &summary(conn, &1)),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{request: request, conn: conn}) do
    resource = summary(conn, request)

    %{
      data: %{
        resource
        | attributes: Map.merge(resource.attributes, detail(request))
      },
      links: %{self: request_url(conn, request)}
    }
  end

  defp summary(conn, request) do
    event = Helpers.primary_event(request)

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
      links: %{self: request_url(conn, request)}
    }
  end

  defp detail(request) do
    event = Helpers.primary_event(request)

    %{
      client_identity: request.client_identity,
      client_auth: client_auth(request),
      destination_credential: destination_credential(request),
      channel_snapshot: snapshot(request.channel_snapshot),
      request: event && http_request(event),
      response: event && http_response(event),
      error_category: error_category(event),
      timing: event && timing(event),
      wiped: request.is_wiped
    }
  end

  defp client_auth(%{client_auth_type: nil}), do: nil

  defp client_auth(request) do
    %{
      type: request.client_auth_type,
      method_id: request.client_webhook_auth_method_id,
      method_name:
        case request.client_webhook_auth_method do
          %{name: name} -> name
          _deleted -> nil
        end
    }
  end

  defp destination_credential(%{destination_credential_id: nil}), do: nil

  defp destination_credential(request) do
    %{
      id: request.destination_credential_id,
      name:
        case request.destination_credential do
          %{credential: %{name: name}} -> name
          _deleted -> nil
        end
    }
  end

  defp snapshot(nil), do: nil

  defp snapshot(snapshot),
    do: Map.take(snapshot, [:name, :destination_url, :lock_version])

  defp http_request(event) do
    %{
      method: event.request_method,
      path: event.request_path,
      query_string: event.request_query_string,
      headers: event.request_headers,
      body: event.request_body_preview,
      body_size: event.request_body_size
    }
  end

  defp http_response(event) do
    %{
      status: event.response_status,
      headers: event.response_headers,
      body: event.response_body_preview,
      body_size: event.response_body_size
    }
  end

  defp error_category(%{error_message: message}) when is_binary(message),
    do: Helpers.error_category(message)

  defp error_category(_event), do: nil

  defp timing(event) do
    %{
      latency_us: event.latency_us,
      queue_us: event.queue_us,
      connect_us: event.connect_us,
      request_send_us: event.request_send_us,
      ttfb_us: event.ttfb_us,
      response_duration_us: event.response_duration_us
    }
  end

  defp request_url(conn, request),
    do: url(conn, ~p"/api/v3/channel_requests/#{request.id}")
end
