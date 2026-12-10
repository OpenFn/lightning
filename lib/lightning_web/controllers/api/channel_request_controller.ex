defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  Lists the requests a project's channels proxied, the Channels tab of the
  History page, alongside the project's work orders.

      GET /api/projects/:project_id/channel_requests
      GET /api/projects/:project_id/channel_requests?channel_id=:channel_id

  Any project member may list them, viewers included.
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.SearchParams
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, filters} <-
           params |> Filters.channel_requests() |> Errors.refuse_parameters() do
      page =
        Channels.list_channel_requests(
          project,
          %SearchParams{channel_id: filters[:channel_id]},
          Filters.page(params)
        )

      render(conn, "index.json", page: page, filters: filters, conn: conn)
    end
  end
end
