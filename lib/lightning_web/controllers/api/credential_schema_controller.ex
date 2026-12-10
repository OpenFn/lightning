defmodule LightningWeb.API.CredentialSchemaController do
  @moduledoc """
  The credential types a credential's body is checked against.

      GET /api/credential_schemas
      GET /api/credential_schemas/:name

  A schema's name is its adaptor's package name, so in the path it is sent
  encoded (`%40openfn%2Flanguage-dhis2`); a short name such as `dhis2` also
  works. Both routes answer 503 `not_ready` before the adaptor catalogue
  first loads.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.FallbackController
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # Reading schemas reveals nothing about any credential, so the grant is all
  # it asks.
  plug AuthorizeAction, {:credentials, :create_credential}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, _params) do
    with {:ok, schemas} <- Credentials.list_credential_schemas() do
      json(conn, %{data: schemas})
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, %{"name" => name}) do
    with {:ok, schema} <- Credentials.get_credential_schema(name) do
      json(conn, %{data: schema})
    end
  end
end
