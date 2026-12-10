defmodule LightningWeb.API.AuthProviderController do
  @moduledoc """
  The instance's single sign-on provider, for superusers.

      GET    /api/auth_provider
      PUT    /api/auth_provider         {"name", "discovery_url", "client_id", "client_secret"}
      DELETE /api/auth_provider
      POST   /api/auth_provider/tests   (same body as PUT; saves nothing)

  The client secret is never returned. `PUT` and the test fetch the discovery
  document first, and a document that can't be fetched is a 422 with a
  `discovery_failed` entry at `#/discovery_url`.
  """
  use LightningWeb, :controller

  alias Lightning.AuthProviders
  alias Lightning.Policies.Permissions
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:users, :manage_auth_provider}

  @accepted ~w(name discovery_url client_id client_secret)a

  def show(conn, _params) do
    with :ok <- permit(conn) do
      case AuthProviders.get_existing() do
        nil -> {:error, :not_found}
        config -> json(conn, %{data: render_config(config)})
      end
    end
  end

  def update(conn, _params) do
    existing = AuthProviders.get_existing()

    with :ok <- permit(conn),
         {:ok, checked} <- check(conn, existing),
         {:ok, config, outcome} <- AuthProviders.put_config(existing, checked) do
      conn
      |> put_status(if(outcome == :created, do: :created, else: :ok))
      |> json(%{data: render_config(config)})
    end
  end

  @doc """
  Checks the settings as `PUT` would, fetching the discovery document, but
  saves nothing. Answers 200 with the settings as they would be saved.
  """
  def test(conn, _params) do
    existing = AuthProviders.get_existing()

    with :ok <- permit(conn),
         {:ok, checked} <- check(conn, existing) do
      json(conn, %{data: render_config(Ecto.Changeset.apply_changes(checked))})
    end
  end

  def delete(conn, _params) do
    with :ok <- permit(conn) do
      case AuthProviders.get_existing() do
        nil ->
          {:error, :not_found}

        config ->
          AuthProviders.remove_config(config)
          send_resp(conn, :no_content, "")
      end
    end
  end

  defp permit(conn),
    do:
      Permissions.permit(:users, :manage_auth_provider, conn.assigns.scope, nil)

  defp check(conn, existing) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      unknown = Request.unknown_keys(body, [], @accepted)
      changeset = AuthProviders.check_config(existing, body)

      case Errors.refuse(unknown ++ Errors.from_changeset(changeset)) do
        :ok -> {:ok, changeset}
        error -> error
      end
    end
  end

  defp render_config(config) do
    Map.take(config, [
      :name,
      :discovery_url,
      :client_id,
      :redirect_uri,
      :inserted_at,
      :updated_at
    ])
  end
end
