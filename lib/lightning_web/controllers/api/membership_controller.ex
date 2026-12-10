defmodule LightningWeb.API.MembershipController do
  @moduledoc """
  A project's memberships, the `project-memberships` that
  `include=members` brings on a project. Only `/api/v3` routes here.

      DELETE /api/v3/projects/:project_id/memberships/:id

  Removing a membership takes the collaborator off the project and unlinks the
  credentials they own from it. It answers 204.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MembershipJSON

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @doc """
  Removes the membership from the path's project.

  An admin or owner may. The owner can't be removed, an admin can't remove
  themselves, and in a sandbox an admin or owner of the parent project can't be
  removed: each answers 409 `not_removable`. The service account is refused
  with 403, since a removal is recorded against a person.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    # The service account is refused before any lookup, since its answer
    # never depends on the membership.
    with {:ok, actor} <- person(conn.assigns.current_resource),
         {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :remove_project_user},
             Request.param(conn, "id"),
             &get_membership/2
           ),
         {:ok, _removed} <- Projects.remove_project_user(project_user, actor) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(%User{} = user), do: {:ok, user}
  defp person(_service_account), do: {:error, :forbidden}

  defp get_membership(project_id, id) do
    case Projects.get_project_user_for_project(id, %Project{id: project_id}) do
      nil -> {:error, :not_found}
      project_user -> {:ok, project_user}
    end
  end
end
