defmodule LightningWeb.API.MembershipController do
  @moduledoc """
  A project's collaborators, as `project-memberships`. Only `/api/v3` routes
  here.

      DELETE /api/v3/projects/:project_id/members/:id

  `:id` is the membership's id, as `include=members` on a project lists it.
  Removing answers 204 and unlinks the credentials the collaborator owns from
  the project. The project's owner, the caller's own membership and, in a
  sandbox, an admin or owner of a parent project are refused with 409
  `member_protected`.
  """
  use LightningWeb, :controller

  alias Lightning.Projects
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MembershipJSON

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :remove_project_user},
             Request.param(conn, "id"),
             &Projects.fetch_project_user_in/2
           ),
         {:ok, _removed} <-
           Projects.remove_project_user(
             project_user,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end
end
