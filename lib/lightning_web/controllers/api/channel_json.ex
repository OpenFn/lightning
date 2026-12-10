defmodule LightningWeb.API.ChannelJSON do
  @moduledoc """
  Channels and their recorded requests as resource objects.
  """
  alias Lightning.Channels.ChannelRequest
  alias LightningWeb.API.Helpers
  alias LightningWeb.ChannelRequestLive.Helpers, as: RequestHelpers

  @redacted ["authorization", "x-api-key", "cookie", "set-cookie"]

  @spec index(Plug.Conn.t(), Scrivener.Page.t(), map()) :: map()
  def index(conn, page, totals) do
    %{
      data: Enum.map(page.entries, &channel(conn, &1)),
      meta: %{
        total_channels: totals.total_channels,
        total_requests: totals.total_requests
      },
      links: Helpers.pagination_links(conn, page, %{})
    }
  end

  @doc """
  One channel, from an entry carrying its `request_count` and
  `last_activity`.
  """
  @spec channel(Plug.Conn.t(), map()) :: map()
  def channel(conn, %{channel: channel} = entry) do
    base = LightningWeb.Router.Helpers.url(conn)

    destination_credential_id =
      case channel.destination_auth_method do
        %{project_credential: %{credential_id: id}} -> id
        _none -> nil
      end

    %{
      type: "channels",
      id: channel.id,
      attributes: %{
        name: channel.name,
        destination_url: channel.destination_url,
        enabled: channel.enabled,
        lock_version: channel.lock_version,
        url: "#{base}/channels/#{channel.id}",
        client_auth_method_ids:
          channel.client_auth_methods
          |> Enum.map(& &1.webhook_auth_method_id)
          |> Enum.sort(),
        destination_credential_id: destination_credential_id,
        request_count: entry.request_count,
        last_activity: entry.last_activity,
        inserted_at: channel.inserted_at,
        updated_at: channel.updated_at
      },
      relationships: %{},
      links: %{
        self: "#{base}/api/projects/#{channel.project_id}/channels/#{channel.id}"
      }
    }
  end

  @spec request_index(Plug.Conn.t(), Scrivener.Page.t(), map()) :: map()
  def request_index(conn, page, filters) do
    %{
      data: Enum.map(page.entries, &request(conn, &1)),
      links: Helpers.pagination_links(conn, page, filters)
    }
  end

  @doc "A recorded request as the list shows it."
  @spec request(Plug.Conn.t(), ChannelRequest.t()) :: map()
  def request(conn, %ChannelRequest{} = request) do
    event = RequestHelpers.primary_event(request)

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
      links: %{
        self:
          "#{LightningWeb.Router.Helpers.url(conn)}/api/channel_requests/#{request.id}"
      }
    }
  end

  @doc """
  A recorded request in full: who called, how they authenticated, the
  destination's response or the error, and timing.
  """
  @spec request_detail(Plug.Conn.t(), ChannelRequest.t()) :: map()
  def request_detail(conn, %ChannelRequest{} = request) do
    event = RequestHelpers.primary_event(request)
    resource = request(conn, request)

    detail = %{
      client_identity: request.client_identity,
      client_auth: client_auth(request),
      destination_credential: destination_credential(request),
      channel_snapshot: snapshot(request.channel_snapshot),
      request: request_part(event),
      response: response_part(event),
      error_category: error_category(event),
      timing: timing(event),
      wiped: request.is_wiped
    }

    %{resource | attributes: Map.merge(resource.attributes, detail)}
  end

  defp client_auth(%{client_auth_type: nil}),
    do: %{type: nil, method_id: nil, method_name: nil}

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

  defp request_part(nil), do: nil

  defp request_part(event) do
    %{
      method: event.request_method,
      path: event.request_path,
      query_string: event.request_query_string,
      headers: redact(event.request_headers),
      body: event.request_body_preview,
      body_size: event.request_body_size
    }
  end

  defp response_part(nil), do: nil
  defp response_part(%{response_status: nil, response_headers: nil}), do: nil

  defp response_part(event) do
    %{
      status: event.response_status,
      headers: redact(event.response_headers),
      body: event.response_body_preview,
      body_size: event.response_body_size
    }
  end

  defp error_category(%{error_message: message}) when is_binary(message),
    do: RequestHelpers.error_category(message)

  defp error_category(_event), do: nil

  defp timing(nil), do: nil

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

  defp redact(nil), do: nil

  defp redact(headers) do
    Enum.map(headers, fn [name, value] ->
      if String.downcase(name) in @redacted,
        do: [name, "[REDACTED]"],
        else: [name, value]
    end)
  end
end
