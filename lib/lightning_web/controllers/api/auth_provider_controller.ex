defmodule LightningWeb.API.AuthProviderController do
  @moduledoc """
  The instance's single sign-on provider, for a superuser's own token only.

      GET    /api/auth_provider
      PUT    /api/auth_provider                   {name, discovery_url, client_id, client_secret}
      DELETE /api/auth_provider
      POST   /api/auth_provider/connection_tests  (the same body as PUT)

  The client secret is never returned. `redirect_uri` is worked out from the
  name on this instance's URL. `PUT` fetches the discovery document before it
  saves, answering 201 when it sets one up and 200 when it replaces one. A
  connection test runs the same checks on the settings it is sent and saves
  nothing, so a configuration can be tested before it is saved; it answers
  200 with the endpoints the discovery document names. A discovery document
  that can't be fetched, or names no authorization or token endpoint, is a
  `discovery_failed` entry at `#/discovery_url` in a 422.
  """
  use LightningWeb, :controller

  alias Lightning.AuthProviders
  alias Lightning.AuthProviders.AuthConfig
  alias Lightning.AuthProviders.WellKnown
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:instance, :manage_auth_provider}

  @accepted [:name, :discovery_url, :client_id, :client_secret]
  @keys Enum.map(@accepted, &Atom.to_string/1)

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    case AuthProviders.get_existing() do
      nil -> {:error, :not_found}
      config -> render_config(conn, config)
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    existing = AuthProviders.get_existing()

    with {:ok, changeset} <- checked(conn, existing),
         {:ok, config} <- AuthProviders.put_config(existing, changeset) do
      conn
      |> put_status(if(existing, do: :ok, else: :created))
      |> render_config(config)
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    case AuthProviders.get_existing() do
      nil ->
        {:error, :not_found}

      config ->
        :ok = AuthProviders.remove_config(config)
        send_resp(conn, :no_content, "")
    end
  end

  @spec test(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def test(conn, _params) do
    with {:ok, changeset} <- checked(conn, AuthProviders.get_existing()) do
      url = Ecto.Changeset.get_field(changeset, :discovery_url)
      {:ok, %WellKnown{} = wellknown} = WellKnown.fetch(url)

      json(conn, %{
        data: %{
          discovery_url: url,
          redirect_uri: Ecto.Changeset.get_field(changeset, :redirect_uri),
          authorization_endpoint: wellknown.authorization_endpoint,
          token_endpoint: wellknown.token_endpoint
        }
      })
    end
  end

  # The body's own errors and the form's answer together; only a body that
  # passes both has its discovery document fetched.
  defp checked(conn, existing) do
    with {:ok, entries} <- Request.check(conn, nil, @accepted) do
      changeset =
        AuthProviders.api_changeset(existing, Map.take(conn.body_params, @keys))

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
           %Ecto.Changeset{valid?: true} = changeset <-
             AuthProviders.check_discovery(changeset) do
        {:ok, changeset}
      else
        %Ecto.Changeset{} = refused -> {:error, refused}
        error -> error
      end
    end
  end

  defp render_config(conn, %AuthConfig{} = config) do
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
