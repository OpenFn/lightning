defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  The log of requests sent through a project's channels.

      GET /api/projects/:project_id/channel_requests[?channel_id=]
      GET /api/channel_requests/:id

  Any member of the project may read it, viewers included.
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.SearchParams
  alias LightningWeb.API.ChannelJSON
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:channels, :access_channels}

  @access {:channels, :access_channels}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access
           ),
         {:ok, filters} <- filters(conn) do
      page =
        Channels.list_channel_requests(
          project,
          struct(SearchParams, filters),
          Filters.page(params)
        )

      json(conn, ChannelJSON.request_index(conn, page, filters))
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, request} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             @access,
             &Channels.get_channel_request_project_id/1,
             &Channels.fetch_channel_request_for_project/2
           ) do
      json(conn, %{data: ChannelJSON.request_detail(conn, request)})
    end
  end

  defp filters(conn) do
    case conn.query_params do
      %{"channel_id" => _} ->
        with {:ok, id} <- Request.id(Request.param(conn, "channel_id")),
             do: {:ok, %{channel_id: id}}

      _none ->
        {:ok, %{}}
    end
  end
end
