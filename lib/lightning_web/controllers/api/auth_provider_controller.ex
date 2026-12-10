defmodule LightningWeb.API.AuthProviderController do
  @moduledoc """
  The instance's single sign-on provider, for superusers' personal access
  tokens only.

      GET    /api/auth_provider
      PUT    /api/auth_provider        {"name", "discovery_url", "client_id", "client_secret"}
      DELETE /api/auth_provider
      POST   /api/auth_provider/tests  the same body as PUT

  The provider is answered as `{"data": {"name", "discovery_url", "client_id",
  "redirect_uri", "inserted_at", "updated_at"}}`; the client secret is never
  returned. `PUT` fetches the discovery document before it saves, and answers
  201 when it sets one up and 200 when it replaces one. `client_secret` is
  required when setting one up and kept when left out of a replace.

  `POST /api/auth_provider/tests` checks a configuration, new or a change to
  the stored one, exactly as `PUT` would, without saving it. It answers 200
  with the provider as it would be saved, `inserted_at` and `updated_at` left
  `null` when none is stored, or the 422 `PUT` would answer.
  """
  use LightningWeb, :controller

  alias Lightning.AuthProviders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:users, :manage_auth_provider}

  @accepted [:name, :discovery_url, :client_id, :client_secret]

  def show(conn, _params) do
    case AuthProviders.get_existing() do
      nil -> {:error, :not_found}
      config -> render_provider(conn, config)
    end
  end

  def update(conn, _params) do
    existing = AuthProviders.get_existing()

    with {:ok, changeset} <- checked(conn, existing),
         {:ok, saved} <- AuthProviders.put_provider(existing, changeset) do
      conn
      |> put_status(if(existing, do: :ok, else: :created))
      |> render_provider(saved)
    end
  end

  def test(conn, _params) do
    existing = AuthProviders.get_existing()

    with {:ok, changeset} <- checked(conn, existing) do
      provider =
        changeset
        |> Ecto.Changeset.apply_changes()
        |> Map.from_struct()
        |> Map.merge(%{
          inserted_at: existing && existing.inserted_at,
          updated_at: existing && existing.updated_at
        })

      render_provider(conn, provider)
    end
  end

  def delete(conn, _params) do
    case AuthProviders.get_existing() do
      nil ->
        {:error, :not_found}

      config ->
        {:ok, _config} = AuthProviders.remove_provider(config)
        send_resp(conn, :no_content, "")
    end
  end

  # The body's own problems and the settings' answer together in one 422.
  # The provider is only asked once everything else is valid.
  defp checked(conn, existing) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      attrs = Map.take(body, Enum.map(@accepted, &Atom.to_string/1))
      unknown = Request.unknown_keys(body, [], @accepted)
      changeset = AuthProviders.change_provider(existing, attrs)

      changeset =
        if unknown == [],
          do: AuthProviders.test_provider(changeset),
          else: changeset

      with :ok <- Errors.refuse(unknown ++ Errors.from_changeset(changeset)),
           do: {:ok, changeset}
    end
  end

  defp render_provider(conn, config) do
    json(conn, %{
      data:
        Map.take(config, [
          :name,
          :discovery_url,
          :client_id,
          :redirect_uri,
          :inserted_at,
          :updated_at
        ])
    })
  end
end
