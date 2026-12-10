defmodule LightningWeb.API.ChannelRequestJSON do
  @moduledoc """
  The channel request log view: `channel_requests` resource objects. The list
  gives each request's outcome; a single request adds who called, how they
  authenticated, the channel as it was, the request and response, and timing.
  """
  import LightningWeb.API.Helpers

  alias LightningWeb.ChannelRequestLive.Helpers
  alias LightningWeb.Router.Helpers, as: Routes

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{request: request, conn: conn}) do
    resource = resource(conn, request)

    %{
      data: %{
        resource
        | attributes: Map.merge(resource.attributes, detail(request))
      },
      included: [],
      links: %{self: request_url(conn, request)}
    }
  end

  defp resource(conn, request) do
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
      request: event && request_part(event),
      response: event && response_part(event),
      error_category: error_category(event),
      timing: event && timing(event),
      wiped: request.is_wiped
    }
  end

  defp client_auth(request) do
    method = request.client_webhook_auth_method

    %{
      type: request.client_auth_type,
      method_id: request.client_webhook_auth_method_id,
      method_name: method && method.name
    }
  end

  defp destination_credential(%{destination_credential_id: nil}), do: nil

  defp destination_credential(request) do
    credential =
      case request.destination_credential do
        %{credential: %{} = credential} -> credential
        _ -> nil
      end

    %{
      id: request.destination_credential_id,
      name: credential && credential.name
    }
  end

  defp snapshot(nil), do: nil

  defp snapshot(snapshot),
    do: Map.take(snapshot, [:name, :destination_url, :lock_version])

  defp request_part(event) do
    %{
      method: event.request_method,
      path: event.request_path,
      query_string: event.request_query_string,
      headers: event.request_headers,
      body: event.request_body_preview,
      body_size: event.request_body_size
    }
  end

  defp response_part(event) do
    %{
      status: event.response_status,
      headers: event.response_headers,
      body: event.response_body_preview,
      body_size: event.response_body_size
    }
  end

  defp error_category(%{error_message: code}) when is_binary(code),
    do: Helpers.error_category(code)

  defp error_category(_event), do: nil

  defp timing(event) do
    Map.take(event, [
      :latency_us,
      :queue_us,
      :connect_us,
      :request_send_us,
      :ttfb_us,
      :response_duration_us
    ])
  end

  defp request_url(conn, request),
    do: Routes.api_channel_request_url(conn, :show, request.id)
end
