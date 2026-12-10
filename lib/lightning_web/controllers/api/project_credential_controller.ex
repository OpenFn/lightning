defmodule LightningWeb.API.ProjectCredentialController do
  @moduledoc """
  Linking a credential to a project, and unlinking it.

      PUT    /api/projects/:project_id/credentials/:id
      DELETE /api/projects/:project_id/credentials/:id

  The parent is the project. Linking needs editor or above there, and that the
  caller may edit the credential (its owner, or the service account), and that
  the credential's owner is a member of the project. Unlinking needs the
  credential's owner, a project owner or admin, or the service account.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias Lightning.Policies.Permissions
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :create_project_credential}
       when action == :update

  plug AuthorizeAction,
       {:credentials, :unlink_project_credential}
       when action == :delete

  @doc """
  Links the credential to the project, and so to the project's sandboxes.
  Answers 201 when it links and 200 when it was linked already.
  """
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_project_credential}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, credential} <- fetch(id),
         :ok <-
           Permissions.permit(:credentials, :edit_credential, scope, credential) do
      if Credentials.linked_to_project?(credential, project.id) do
        CredentialController.render_credential(conn, credential)
      else
        link(conn, credential, project)
      end
    end
  end

  defp link(conn, credential, project) do
    with :ok <- owner_is_member(credential, project),
         {:ok, credential} <-
           Credentials.update_credential(
             credential,
             %{
               "project_credentials" =>
                 Enum.map(
                   credential.project_credentials,
                   &%{"id" => &1.id, "project_id" => &1.project_id}
                 ) ++ [%{"project_id" => project.id}]
             },
             conn.assigns.current_resource
           ) do
      conn
      |> put_status(:created)
      |> CredentialController.render_credential(credential)
    end
  end

  defp owner_is_member(credential, project) do
    case Credentials.projects_without_access(credential.user_id, [project.id]) do
      [] ->
        :ok

      _missing ->
        Errors.refuse([
          Errors.entry(
            {:path, :project_id},
            {"the credential's owner is not a member of this project",
             code: :no_access}
          )
        ])
    end
  end

  @doc """
  Unlinks the credential from the project. Jobs in the project that used it
  lose it; links to the project's sandboxes stay. A credential that isn't
  linked answers 404.
  """
  def delete(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, credential} <- fetch(id),
         true <-
           Credentials.linked_to_project?(credential, project.id) ||
             {:error, :not_found},
         :ok <- may_unlink(scope, project, credential),
         {:ok, _credential} <-
           Credentials.unlink_from_project(
             credential,
             project.id,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp may_unlink(scope, project, credential) do
    case Permissions.permit(:credentials, :edit_credential, scope, credential) do
      :ok ->
        :ok

      _not_owner ->
        with {:ok, _project} <-
               Target.project(
                 scope,
                 project,
                 {:credentials, :unlink_project_credential}
               ),
             do: :ok
    end
  end

  defp fetch(id) do
    case Credentials.get_credential(id) do
      nil -> {:error, :not_found}
      credential -> {:ok, Credentials.preload_links(credential)}
    end
  end
end
