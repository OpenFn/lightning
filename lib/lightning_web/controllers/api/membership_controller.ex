defmodule LightningWeb.API.MembershipController do
  @moduledoc """
  A project's collaborators, by their `project-memberships` id, the id
  `GET /api/v3/projects/:id?include=members` gives each one.

      DELETE /api/v3/projects/:project_id/members/:id

  Only `/api/v3` routes to it.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias Lightning.Projects.Sandboxes
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.MembershipJSON

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @remove {:project_users, :remove_project_user}

  @doc """
  Removes a collaborator from the project, and unlinks the credentials they
  own from it. Admins and owners may.

  Answers 204. It is 403 `forbidden`, after the membership is found, for the
  project's owner, for an admin removing themselves, and, on a sandbox, for an
  admin or owner of its parent project. The service account, which has no
  person to record as the remover, is refused with 403 too.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    actor = conn.assigns.current_resource

    # Decided before the lookup, since it needs no record.
    with :ok <- person(actor),
         {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @remove,
             Request.param(conn, "id"),
             &get_membership/2
           ),
         :ok <- removable(project_user, actor) do
      Projects.delete_project_user!(project_user, actor)
      send_resp(conn, :no_content, "")
    end
  end

  defp get_membership(project_id, id) do
    case Projects.get_project_user_for_project(id, %Project{id: project_id},
           include: [:user, :project]
         ) do
      nil -> {:error, :not_found}
      project_user -> {:ok, project_user}
    end
  end

  defp person(%User{}), do: :ok
  defp person(_service_account), do: {:error, :forbidden}

  defp removable(%ProjectUser{role: :owner}, _actor), do: {:error, :forbidden}

  defp removable(%ProjectUser{user_id: user_id}, %User{id: user_id}),
    do: {:error, :forbidden}

  defp removable(%ProjectUser{project: project, user: user}, _actor) do
    if Project.sandbox?(project) and Sandboxes.parent_admin?(project, user),
      do: {:error, :forbidden},
      else: :ok
  end
end
