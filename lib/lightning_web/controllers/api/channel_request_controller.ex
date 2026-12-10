defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  Lists the requests a project's channels have proxied, the history the
  History page shows beside work orders.
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.SearchParams
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @doc """
  Lists a project's channel requests, newest first, paged. `channel_id`
  narrows them to one channel's; one that isn't a UUID is 400
  `invalid_parameter`.

  ## Examples

      GET /api/projects/:project_id/channel_requests?channel_id=…
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, filters} <- filters(conn, params) do
      page =
        Channels.list_channel_requests(
          project,
          %SearchParams{channel_id: filters[:channel_id]},
          Filters.page(params)
        )

      render(conn, "index.json", page: page, filters: filters, conn: conn)
    end
  end

  defp filters(_conn, params) when not is_map_key(params, "channel_id"),
    do: {:ok, %{}}

  defp filters(conn, _params) do
    with {:ok, id} <- Request.id(Request.param(conn, "channel_id")),
         do: {:ok, %{channel_id: id}}
  end
end
