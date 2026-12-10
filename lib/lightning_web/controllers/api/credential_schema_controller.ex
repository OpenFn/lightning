defmodule LightningWeb.API.CredentialSchemaController do
  @moduledoc """
  The credential types, and the JSON Schema each one's body is checked
  against. A schema's name is its adaptor's package name; a short name such as
  `dhis2` is accepted in the path. `raw` takes any object, so it has none.

      GET /api/credential_schemas
      GET /api/credential_schemas/:name

  Open to anyone holding `credentials:write`. 503 `not_ready` while the
  adaptor catalogue hasn't loaded.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.FallbackController
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:project_users, :list_project_credentials}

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
