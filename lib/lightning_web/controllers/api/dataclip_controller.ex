defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Reading a dataclip, the input or output of a step or a saved input, and
  naming it so the project's retention policy keeps it.

      GET /api/dataclips/:id
      PATCH /api/dataclips/:id  {"name": "patient-sample"}

  Both are for people: the service account is refused before the dataclip is
  looked up. Reading needs standing on the dataclip's project; naming needs
  the editor role or above.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias Lightning.Policies.Permissions
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :read_run_details} when action == :show

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :name_dataclip} when action == :update

  @doc """
  Shows a dataclip with its body, scrubbed of credential values.
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, dataclip} <- dataclip_for(conn, :read_run_details) do
      render_dataclip(conn, dataclip)
    end
  end

  @doc """
  Names a dataclip, or removes its name with `null`. Names are unique within
  the project.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, dataclip} <- dataclip_for(conn, :name_dataclip),
         {:ok, entries} <- Request.check(conn, nil, [:name]),
         :ok <- Errors.refuse(entries ++ name_entries(conn.body_params)),
         {:ok, dataclip} <-
           Invocation.update_dataclip_name(
             dataclip,
             conn.body_params["name"],
             conn.assigns.scope.actor
           ) do
      render_dataclip(conn, dataclip)
    end
  end

  defp name_entries(%{"name" => name}) when is_binary(name) or is_nil(name),
    do: []

  defp name_entries(%{"name" => _other}),
    do: [Errors.entry([:name], {"is invalid", validation: :cast, type: :string})]

  defp name_entries(_body),
    do: [Errors.entry([:name], {"can't be blank", validation: :required})]

  defp render_dataclip(conn, dataclip) do
    render(conn, "show.json",
      dataclip: dataclip,
      body: Invocation.dataclip_body_for_reading(dataclip),
      conn: conn
    )
  end

  defp dataclip_for(conn, action) do
    scope = conn.assigns.scope

    with :ok <- Permissions.permit(:runs, action, scope, nil) do
      Target.in_project_of(
        scope,
        Request.param(conn, "id"),
        {:runs, action},
        &Invocation.get_dataclip_project_id/1,
        &Invocation.get_dataclip_for_project/2
      )
    end
  end
end
