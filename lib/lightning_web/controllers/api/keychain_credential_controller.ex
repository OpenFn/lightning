defmodule LightningWeb.API.KeychainCredentialController do
  @moduledoc """
  A project's keychain credentials. A keychain picks one of the project's
  credentials for each run by reading a value from the run's input with a
  JSONPath, falling back to its default credential. It belongs to the project.

      GET    /api/projects/:project_id/keychain_credentials
      PUT    /api/projects/:project_id/keychain_credentials/:id
      DELETE /api/projects/:project_id/keychain_credentials/:id

  Listing is open to any member who may list the project's credentials.
  Writing needs a project owner or admin, or a support user on a project that
  allows support access (`Lightning.Policies.Credentials`). The context writes
  on behalf of a person, so the service account may list but not write.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Credentials
  alias Lightning.Credentials.KeychainCredential
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :list_project_credentials}
       when action == :index

  plug AuthorizeAction,
       {:credentials, :create_keychain_credential}
       when action == :update

  plug AuthorizeAction,
       {:credentials, :delete_keychain_credential}
       when action == :delete

  @accepted [:id, :name, :path, :default_credential_id]

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      json(conn, %{
        data:
          project
          |> Credentials.list_keychain_credentials_for_project()
          |> Enum.map(&keychain/1)
      })
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params

    with {:ok, actor} <- person(conn),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:credentials, :create_keychain_credential}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- target(id, project),
         :ok <- Request.check_object(body),
         :ok <- Errors.refuse(Request.unknown_keys(body, [], @accepted)),
         :ok <- Errors.refuse(id_entries(body, id)) do
      attrs = Map.take(body, ["name", "path", "default_credential_id"])

      case target do
        :new ->
          keychain =
            actor
            |> Credentials.new_keychain_credential(project)
            |> Map.put(:id, id)

          with {:ok, keychain} <-
                 refusal(
                   Credentials.create_keychain_credential(keychain, attrs, actor)
                 ) do
            conn |> put_status(:created) |> render_one(keychain.id, project)
          end

        keychain ->
          with {:ok, keychain} <-
                 refusal(
                   Credentials.update_keychain_credential(keychain, attrs, actor)
                 ) do
            render_one(conn, keychain.id, project)
          end
      end
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, actor} <- person(conn),
         {:ok, keychain} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:credentials, :delete_keychain_credential},
             Request.param(conn, "id"),
             &get_in_project/2
           ),
         {:ok, _deleted} <-
           refusal(Credentials.delete_keychain_credential(keychain, actor)) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(%{assigns: %{current_resource: %User{} = user}}), do: {:ok, user}
  defp person(_conn), do: {:error, :forbidden}

  defp refusal({:error, :unauthorized}), do: {:error, :forbidden}
  defp refusal(result), do: result

  defp id_entries(%{"id" => id}, id), do: []

  defp id_entries(%{"id" => _other}, _id),
    do: [Errors.entry([:id], {"must match the path", code: :mismatch})]

  defp id_entries(_body, _id), do: []

  # A free id creates; one held in this project replaces; one held by another
  # project's keychain is 409 `id_taken`.
  defp target(id, project) do
    case Credentials.get_keychain_credential(id) do
      nil ->
        {:ok, :new}

      %KeychainCredential{project_id: pid} = kc when pid == project.id ->
        {:ok, kc}

      _elsewhere ->
        {:error, :id_taken}
    end
  end

  defp get_in_project(project_id, id) do
    case Credentials.get_keychain_credential(id) do
      %KeychainCredential{project_id: ^project_id} = kc -> {:ok, kc}
      _missing -> {:error, :not_found}
    end
  end

  defp render_one(conn, id, project) do
    keychain =
      project
      |> Credentials.list_keychain_credentials_for_project()
      |> Enum.find(&(&1.id == id))

    json(conn, %{data: keychain(keychain)})
  end

  defp keychain(%KeychainCredential{} = kc) do
    %{
      id: kc.id,
      project_id: kc.project_id,
      name: kc.name,
      path: kc.path,
      default_credential_id: kc.default_credential_id,
      default_credential_name:
        kc.default_credential && kc.default_credential.name,
      created_by:
        kc.created_by && %{id: kc.created_by.id, email: kc.created_by.email},
      inserted_at: kc.inserted_at,
      updated_at: kc.updated_at
    }
  end
end
