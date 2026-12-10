defmodule LightningWeb.API.KeychainCredentialController do
  @moduledoc """
  A project's keychain credentials. A keychain picks one of the project's
  credentials for each run, by reading a value from the run's input with a
  JSONPath, falling back to a default credential.

      GET /api/projects/:project_id/keychain_credentials
      PUT /api/projects/:project_id/keychain_credentials/:id
      DELETE /api/projects/:project_id/keychain_credentials/:id

  Any project member may list them. Writing needs a project owner or admin, a
  support user on a project that allows support access, or the service
  account. The project is the parent: a caller with permission there hears
  404 for an unknown keychain and 400 for a malformed id, and anyone else 403.
  """
  use LightningWeb, :controller

  import LightningWeb.API.Helpers, only: [pagination_links: 3]

  alias Lightning.Credentials
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :list_project_credentials}
       when action == :index

  plug AuthorizeAction,
       {:credentials, :create_keychain_credential}
       when action in [:update, :delete]

  @accepted [:id, :name, :path, :default_credential_id]

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      page =
        Credentials.paginate_keychain_credentials_for_project(
          project,
          Filters.page(params)
        )

      json(conn, %{
        data: Enum.map(page.entries, &keychain_data/1),
        links: pagination_links(conn, page, %{})
      })
    end
  end

  @doc """
  Creates the keychain under the path's id, or replaces the one that has it.
  Answers 201 on create and 200 on replace. An id held by a keychain in
  another project answers 409 `id_taken`.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:credentials, :create_keychain_credential}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- put_target(project.id, id),
         {:ok, key_entries} <- Request.check(conn, id, @accepted),
         :ok <- Errors.refuse(key_entries) do
      attrs =
        Map.take(conn.body_params, ["name", "path", "default_credential_id"])

      write(conn, target, project, id, attrs)
    end
  end

  defp put_target(project_id, id) do
    case Credentials.get_keychain_credential_for_project(project_id, id) do
      {:ok, keychain} ->
        {:ok, keychain}

      {:error, :not_found} ->
        if Credentials.get_keychain_credential(id),
          do: {:error, :id_taken},
          else: {:ok, :new}
    end
  end

  defp write(conn, :new, project, id, attrs) do
    actor = conn.assigns.current_resource

    with {:ok, creator} <- creator(actor) do
      keychain = %{
        Credentials.new_keychain_credential(creator, project)
        | id: id
      }

      case Credentials.create_keychain_credential(keychain, attrs, actor) do
        {:ok, keychain} ->
          {:ok, keychain} =
            Credentials.get_keychain_credential_for_project(
              project.id,
              keychain.id
            )

          conn |> put_status(:created) |> json(%{data: keychain_data(keychain)})

        {:error, :unauthorized} ->
          {:error, :forbidden}

        error ->
          error
      end
    end
  end

  defp write(conn, keychain, project, _id, attrs) do
    case Credentials.update_keychain_credential(
           keychain,
           attrs,
           conn.assigns.current_resource
         ) do
      {:ok, keychain} ->
        {:ok, keychain} =
          Credentials.get_keychain_credential_for_project(
            project.id,
            keychain.id
          )

        json(conn, %{data: keychain_data(keychain)})

      {:error, :unauthorized} ->
        {:error, :forbidden}

      error ->
        error
    end
  end

  # A keychain records the person who created it, so the service account,
  # which is no person, can't create one. It can replace and delete them.
  defp creator(%Lightning.Accounts.User{} = user), do: {:ok, user}
  defp creator(_service_account), do: {:error, :forbidden}

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, keychain} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:credentials, :delete_keychain_credential},
             Request.param(conn, "id"),
             &Credentials.get_keychain_credential_for_project/2
           ),
         {:ok, _deleted} <-
           delete_keychain(keychain, conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end

  defp delete_keychain(keychain, actor) do
    case Credentials.delete_keychain_credential(keychain, actor) do
      {:error, :unauthorized} -> {:error, :forbidden}
      result -> result
    end
  end

  defp keychain_data(keychain) do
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
