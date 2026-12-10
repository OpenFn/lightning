defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  The request log of a project's channels, on `/api/v3` only.

      GET /api/v3/projects/:project_id/channel_requests[?channel_id=]
      GET /api/v3/channel_requests/:id

  Any member of the project reads it, viewers included. A single request's
  project is found from the request itself, so, as on other top-level routes,
  only the service account would learn that an id names nothing; everyone
  else hears 403 `forbidden` for it.
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.SearchParams
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.ChannelRequestJSON

  plug LightningWeb.Plugs.AuthorizeAction, {:project_users, :access_project}

  @access_project {:project_users, :access_project}

  @doc """
  A page of the project's channel requests, newest first. `channel_id`
  narrows it to one channel; one that isn't a UUID is 400
  `invalid_parameter`, and one from another project matches nothing.
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project
           ),
         {:ok, filters} <- channel_filter(conn) do
      render(conn, "index.json",
        page:
          Channels.list_channel_requests(
            project,
            %SearchParams{channel_id: filters[:channel_id]},
            Map.new(Filters.page(params))
          ),
        filters: filters,
        conn: conn
      )
    end
  end

  defp channel_filter(conn) do
    case Map.fetch(conn.query_params, "channel_id") do
      :error ->
        {:ok, %{}}

      {:ok, value} ->
        case Request.id({{:parameter, "channel_id"}, value}) do
          {:ok, id} -> {:ok, %{channel_id: id}}
          error -> error
        end
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, request} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             @access_project,
             &Channels.channel_request_project_id/1,
             &Channels.fetch_channel_request_for_project/2
           ) do
      render(conn, "show.json", request: request, conn: conn)
    end
  end
end
