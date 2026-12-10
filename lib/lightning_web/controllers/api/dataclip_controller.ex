defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Reads a dataclip with its body, and names one so it can be reused as an
  input.

      GET /api/dataclips/:id
      PATCH /api/dataclips/:id

  A body is scrubbed of credential values before it is sent. A named
  dataclip is kept when the project's retention policy erases the others;
  naming it `null` gives that up.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :read_run_data} when action == :show

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :name_dataclip} when action == :update

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, dataclip} <- fetch(conn, {:runs, :read_run_data}) do
      render_dataclip(conn, dataclip)
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, dataclip} <- fetch(conn, {:runs, :name_dataclip}),
         {:ok, unknown} <- Request.check(conn, dataclip.id, [:name]),
         {:ok, name} <- read_name(conn.body_params, unknown),
         {:ok, dataclip} <-
           Invocation.update_dataclip_name(
             dataclip,
             name,
             conn.assigns.current_resource
           ) do
      render_dataclip(conn, dataclip)
    end
  end

  defp fetch(conn, permission) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Invocation.get_dataclip_project_id/1,
      &Invocation.get_dataclip_for_project/2
    )
  end

  defp read_name(body, unknown) do
    entries =
      case body do
        %{"name" => name} when is_binary(name) or is_nil(name) -> []
        %{"name" => _} -> [entry({"is not a string or null", code: :type})]
        _ -> [entry({"can't be blank", code: :required})]
      end

    case unknown ++ entries do
      [] -> {:ok, body["name"]}
      entries -> Errors.refuse(entries)
    end
  end

  defp entry(detail), do: Errors.entry([:name], detail)

  defp render_dataclip(conn, dataclip) do
    conn
    |> put_view(json: LightningWeb.API.DataclipJSON)
    |> render(:show,
      dataclip: dataclip,
      body: Invocation.get_scrubbed_dataclip_body(dataclip),
      conn: conn
    )
  end
end
