defmodule LightningWeb.API.MembershipController do
  @moduledoc """
  A project's memberships, on `/api/v3` only.

      DELETE /api/v3/projects/:project_id/memberships/:id

  Removes a collaborator, named by the membership's id (the `id` of a
  `project-memberships` resource), and unlinks their credentials from the
  project. Needs admin or owner on the project. Answers 204.

  Nobody may remove the owner, an admin themselves, or from a sandbox an owner
  or admin of its parent project: each is 403 `forbidden`.
  """
  use LightningWeb, :controller

  alias Lightning.Projects
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MembershipJSON

  @remove {:project_users, :remove_project_user}

  plug AuthorizeAction, @remove when action == :delete

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @remove,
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
