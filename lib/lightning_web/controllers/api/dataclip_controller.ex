defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Reading a dataclip with its body, and naming one so it can be reused as
  input and is kept when retention erases other data. v3 only:

      GET /api/v3/dataclips/:id
      PATCH /api/v3/dataclips/:id

  The body is scrubbed of credential values as the app's own dataclip route
  scrubs it.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.DataclipScrubber
  alias Lightning.Invocation
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.DataclipJSON

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action == :show

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :edit_workflow}
       when action == :update

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, dataclip} <- find(conn, {:project_users, :access_project}) do
      render(conn, "show.json",
        dataclip: dataclip,
        body: body(dataclip),
        conn: conn
      )
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with :ok <- person_only(conn.assigns.scope),
         {:ok, dataclip} <- find(conn, {:project_users, :edit_workflow}),
         {:ok, body} <-
           Request.document(conn, "dataclips",
             attributes: [:name],
             id: dataclip.id
           ),
         :ok <- Errors.refuse(body.entries ++ name_entries(body.attributes)),
         {:ok, updated} <-
           rename(dataclip, body.attributes["name"], conn.assigns.scope.actor) do
      render(conn, "show.json",
        dataclip: updated,
        body: body(updated),
        conn: conn
      )
    end
  end

  defp rename(dataclip, name, actor) do
    case Invocation.update_dataclip_name(dataclip, name, actor) do
      {:ok, updated} ->
        {:ok, updated}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: [:data, :attributes])}

      {:error, _reason} = error ->
        error
    end
  end

  # The audit trail records the user who named the dataclip.
  defp person_only(%{actor: %User{}}), do: :ok
  defp person_only(_scope), do: {:error, :forbidden}

  defp find(conn, permission) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Invocation.get_dataclip_project_id/1,
      &Invocation.get_dataclip_for_project/2
    )
  end

  @name_pointer [:data, :attributes, :name]

  defp name_entries(%{"name" => name}) when is_nil(name) or is_binary(name),
    do: []

  defp name_entries(%{"name" => _other}),
    do: [Errors.entry(@name_pointer, {"is invalid", code: :type})]

  defp name_entries(_attributes),
    do: [Errors.entry(@name_pointer, {"can't be blank", code: :required})]

  # The body as JSON text, scrubbed of credentials for the types that can
  # carry them, decoded so the response carries it as an object.
  defp body(%{wiped_at: wiped_at}) when not is_nil(wiped_at), do: nil

  defp body(dataclip) do
    with_body = Invocation.get_dataclip_with_body!(dataclip.id)

    text =
      if with_body.type in [:step_result, :http_request] do
        DataclipScrubber.scrub_dataclip_body!(%{
          body: with_body.body_json,
          type: with_body.type,
          id: with_body.id
        })
      else
        with_body.body_json
      end

    case text do
      nil -> nil
      text -> Jason.decode!(text)
    end
  end
end
