defmodule LightningWeb.API.KeychainCredentialController do
  @moduledoc """
  A project's keychain credentials. A keychain picks one of the project's
  credentials for each run by reading a value from the run's input with a
  JSONPath, falling back to its default credential.

      GET    /api/projects/:project_id/keychain_credentials
      PUT    /api/projects/:project_id/keychain_credentials/:id
      DELETE /api/projects/:project_id/keychain_credentials/:id

  Any member may list them. Writing needs a project owner or admin, or a
  support user on a project that allows support access
  (`Lightning.Policies.Credentials`). Keychains record the person who created
  them, so the service account, who is no person, hears 403 `forbidden` on
  writes.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Credentials
  alias Lightning.Credentials.KeychainCredential
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :list_project_credentials} when action == :index

  plug AuthorizeAction,
       {:credentials, :create_keychain_credential} when action == :update

  plug AuthorizeAction,
       {:credentials, :delete_keychain_credential} when action == :delete

  @accepted [:id, :name, :path, :default_credential_id]

  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      page =
        Credentials.paginate_keychain_credentials(project, Filters.page(params))

      json(conn, %{
        keychain_credentials: Enum.map(page.entries, &keychain_data/1),
        errors: %{},
        links: Helpers.pagination_links(conn, page, %{})
      })
    end
  end

  @doc """
  Creates the keychain under the path's id, or replaces the one there. An id
  held by a keychain in another project is 409 `id_taken`.
  """
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, %User{} = actor} <- person(conn),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:credentials, :create_keychain_credential}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- target(project.id, id),
         {:ok, entries} <- Request.check(conn, id, @accepted),
         :ok <- Errors.refuse(entries) do
      attrs = Map.take(conn.body_params, ~w(name path default_credential_id))

      case target do
        :new ->
          actor
          |> Credentials.new_keychain_credential(project)
          |> Map.put(:id, id)
          |> Credentials.create_keychain_credential(attrs, actor)
          |> respond(conn, :created)

        keychain ->
          keychain
          |> Credentials.update_keychain_credential(attrs, actor)
          |> respond(conn, :ok)
      end
    end
  end

  defp target(project_id, id) do
    case Credentials.get_keychain_credential_for_project(project_id, id) do
      {:ok, keychain} -> {:ok, keychain}
      {:error, :not_found} -> {:ok, :new}
      error -> error
    end
  end

  defp respond({:ok, keychain}, conn, status) do
    {:ok, keychain} =
      Credentials.get_keychain_credential_for_project(
        keychain.project_id,
        keychain.id
      )

    conn
    |> put_status(status)
    |> json(%{keychain_credential: keychain_data(keychain)})
  end

  defp respond({:error, :unauthorized}, _conn, _status), do: {:error, :forbidden}
  defp respond(error, _conn, _status), do: error

  def delete(conn, _params) do
    with {:ok, %User{} = actor} <- person(conn),
         {:ok, keychain} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:credentials, :delete_keychain_credential},
             Request.param(conn, "id"),
             &get_in_project/2
           ),
         {:ok, _deleted} <-
           Credentials.delete_keychain_credential(keychain, actor) do
      send_resp(conn, :no_content, "")
    end
  end

  defp get_in_project(project_id, id) do
    case Credentials.get_keychain_credential_for_project(project_id, id) do
      {:error, :id_taken} -> {:error, :not_found}
      result -> result
    end
  end

  defp person(%{assigns: %{current_resource: %User{} = user}}), do: {:ok, user}
  defp person(_conn), do: {:error, :forbidden}

  defp keychain_data(%KeychainCredential{} = keychain) do
    %{
      id: keychain.id,
      project_id: keychain.project_id,
      name: keychain.name,
      path: keychain.path,
      default_credential_id: keychain.default_credential_id,
      default_credential_name:
        keychain.default_credential && keychain.default_credential.name,
      created_by:
        keychain.created_by &&
          %{id: keychain.created_by.id, email: keychain.created_by.email},
      inserted_at: keychain.inserted_at,
      updated_at: keychain.updated_at
    }
  end
end
