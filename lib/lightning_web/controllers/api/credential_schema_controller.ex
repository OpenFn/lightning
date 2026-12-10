defmodule LightningWeb.API.CredentialSchemaController do
  @moduledoc """
  The credential types, and the JSON Schema each checks a credential's body
  against. A credential's fields come from its adaptor's schema.

      GET /api/credential_schemas
      GET /api/credential_schemas/:name

  A schema's name is its adaptor's package name, such as
  `@openfn/language-dhis2`, sent URL-encoded in the path. Short names such as
  `dhis2` are accepted. Both answer 503 `not_ready` until the adaptor
  catalogue first loads.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.FallbackController
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # Anyone holding the credentials grant may read the catalogue.
  plug AuthorizeAction, {:credentials, :edit_credential}

  def index(conn, _params) do
    with {:ok, schemas} <- Credentials.list_schemas() do
      json(conn, %{data: schemas})
    end
  end

  def show(conn, %{"name" => name}) do
    with {:ok, schema} <- Credentials.get_schema_document(name) do
      json(conn, %{data: schema})
    end
  end
end
