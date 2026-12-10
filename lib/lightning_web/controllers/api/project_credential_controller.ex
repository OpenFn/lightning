defmodule LightningWeb.API.ProjectCredentialController do
  @moduledoc """
  Links a credential to a project, and unlinks it.

      PUT    /api/projects/:project_id/credentials/:id
      DELETE /api/projects/:project_id/credentials/:id

  The project is the route's parent. Linking needs an editor or above there
  (`:create_project_credential`), and both need the right to edit the
  credential (`:edit_credential`: its owner, or the service account). A
  credential that doesn't exist is 404 to a caller with permission on the
  project. The credential's owner must be a member of the project.

  Linking copies the link to the project's sandboxes, as the app does.
  Unlinking leaves sandbox links, and jobs in the project lose the credential
  through the foreign key.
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

  plug AuthorizeAction, {:credentials, :edit_credential}

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_project_credential}
           ),
         {:ok, credential} <- editable_credential(conn),
         :ok <- Request.check_object(conn.body_params) do
      if Enum.any?(
           credential.project_credentials,
           &(&1.project_id == project.id)
         ) do
        CredentialController.render_credential(conn, credential)
      else
        link(conn, credential, project)
      end
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ),
         {:ok, credential} <- editable_credential(conn),
         {:ok, link} <- held_link(credential, project) do
      links =
        Enum.map(credential.project_credentials, fn held ->
          if held.id == link.id,
            do: %{"id" => held.id, "delete" => "true"},
            else: %{"id" => held.id, "project_id" => held.project_id}
        end)

      with {:ok, _credential} <-
             Credentials.update_credential(
               credential,
               %{"project_credentials" => links},
               conn.assigns.current_resource
             ) do
        send_resp(conn, :no_content, "")
      end
    end
  end

  defp link(conn, credential, project) do
    if Credentials.projects_without_access(credential.user_id, [project.id]) ==
         [] do
      links =
        Enum.map(
          credential.project_credentials,
          &%{"id" => &1.id, "project_id" => &1.project_id}
        ) ++ [%{"project_id" => project.id}]

      case Credentials.update_credential(
             credential,
             %{"project_credentials" => links},
             conn.assigns.current_resource
           ) do
        {:ok, credential} ->
          conn
          |> put_status(:created)
          |> CredentialController.render_credential(credential)

        error ->
          error
      end
    else
      Errors.refuse([
        Errors.entry(
          {:path, :project_id},
          {"the credential's owner is not a member of this project",
           code: :no_access}
        )
      ])
    end
  end

  defp held_link(credential, project) do
    case Enum.find(
           credential.project_credentials,
           &(&1.project_id == project.id)
         ) do
      nil -> {:error, :not_found}
      link -> {:ok, link}
    end
  end

  # The caller already has permission on the project, so it may learn whether
  # the credential exists. Editing it is the owner's or the service account's.
  defp editable_credential(conn) do
    scope = conn.assigns.scope

    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, credential} <- fetch(id),
         :ok <-
           Permissions.permit(:credentials, :edit_credential, scope, credential) do
      {:ok, Credentials.preload_links(credential)}
    end
  end

  defp fetch(id) do
    case Credentials.get_credential(id) do
      nil -> {:error, :not_found}
      credential -> {:ok, credential}
    end
  end
end
