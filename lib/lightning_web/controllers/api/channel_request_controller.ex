defmodule LightningWeb.API.ChannelRequestController do
  @moduledoc """
  The request log of a project's channels.

      GET /api/projects/:project_id/channel_requests[?channel_id=:channel_id]
      GET /api/channel_requests/:id

  Open to any member of the channel's project, viewers included, with a
  person's token. The list is paged, newest first. A `channel_id` that isn't a
  UUID is 400 `invalid_parameter`; one naming no channel in the project gives
  an empty page.

  `GET /api/channel_requests/:id` sits at the top level, so its parent is the
  instance: only the service account may learn which ids exist, and it is
  refused these routes, so an unknown id is 403 to everyone.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Channels
  alias Lightning.Channels.SearchParams
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:project_users, :access_project}

  @read {:project_users, :access_project}

  def index(conn, params) do
    with :ok <- person(conn),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @read
           ),
         {:ok, filters} <- filters(params) do
      page =
        Channels.list_channel_requests(
          project,
          %SearchParams{channel_id: filters[:channel_id]},
          Map.new(Filters.page(params), fn {k, v} -> {Atom.to_string(k), v} end)
        )

      render(conn, "index.json", page: page, filters: filters, conn: conn)
    end
  end

  def show(conn, _params) do
    with :ok <- person(conn),
         {:ok, request} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             @read,
             &Channels.get_channel_request_project_id/1,
             &Channels.fetch_channel_request_for_project/2
           ) do
      render(conn, "show.json", request: request, conn: conn)
    end
  end

  defp person(%{assigns: %{current_resource: %User{}}}), do: :ok
  defp person(_conn), do: {:error, :forbidden}

  defp filters(params) do
    {%{}, %{channel_id: :binary_id}}
    |> cast(params, [:channel_id])
    |> apply_action(:validate)
    |> Errors.refuse_parameters()
  end
end
