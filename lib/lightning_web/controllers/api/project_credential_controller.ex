defmodule LightningWeb.API.ProjectCredentialController do
  @moduledoc """
  Links a credential to a project, and unlinks it.

      PUT /api/projects/:project_id/credentials/:id
      DELETE /api/projects/:project_id/credentials/:id

  Linking needs an editor or above in the project who may also edit the
  credential (its owner, or the service account). Unlinking is open to the
  credential's owner, the project's owners and admins, and the service
  account. The project is the parent, so anyone with standing in it hears 404
  for an unknown credential and 400 for a malformed id.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias Lightning.Policies.Permissions
  alias Lightning.Scope
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:project_users, :create_project_credential}

  @doc """
  Links the credential to the project and its sandboxes. Answers 201 when it
  links and 200 when the link was already there.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_project_credential}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, credential} <- CredentialController.fetch_credential(id),
         :ok <-
           Permissions.permit(:credentials, :edit_credential, scope, credential),
         :ok <- owner_member(credential, project.id),
         {:ok, outcome, credential} <-
           Credentials.link_credential_to_project(
             credential,
             project.id,
             conn.assigns.current_resource
           ) do
      conn
      |> put_status(if outcome == :linked, do: :created, else: :ok)
      |> CredentialController.render_credential(credential)
    end
  end

  @doc """
  Removes the link. Jobs in the project that used the credential lose it.
  Answers 204, or 404 when the credential isn't linked to the project.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, credential} <- linked_credential(project.id, id),
         {:ok, project_scope} <- Scope.fetch(scope, project),
         :ok <-
           Permissions.permit(
             :credentials,
             :unlink_credential,
             project_scope,
             credential
           ),
         {:ok, _credential} <-
           Credentials.unlink_credential_from_project(
             credential,
             project.id,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp linked_credential(project_id, id) do
    with {:ok, credential} <- CredentialController.fetch_credential(id) do
      if Enum.any?(
           credential.project_credentials,
           &(&1.project_id == project_id)
         ),
         do: {:ok, credential},
         else: {:error, :not_found}
    end
  end

  defp owner_member(credential, project_id) do
    case Credentials.projects_without_access(credential.user_id, [project_id]) do
      [] ->
        :ok

      _missing ->
        Errors.refuse([
          Errors.entry(
            {:path, "project_id"},
            {"the credential's owner is not a member of this project",
             code: :no_access}
          )
        ])
    end
  end
end
