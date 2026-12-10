defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  Lists the requests a project's channels proxied, newest first, the History
  page's Channels tab beside its work orders.

      GET /api/projects/:project_id/channel_requests
      GET /api/projects/:project_id/channel_requests?channel_id=...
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

  @doc """
  A page of the project's channel requests, to any person with access to the
  project, viewers included. A `channel_id` that isn't a UUID is 400
  `invalid_parameter`.
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    scope = conn.assigns.scope

    with :ok <- Target.person(scope),
         {:ok, project} <-
           Target.project(
             scope,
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
