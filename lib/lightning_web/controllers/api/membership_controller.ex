defmodule LightningWeb.API.MembershipController do
  @moduledoc """
  A project's memberships, the `project-memberships` resource. v3 only.

      DELETE /api/v3/projects/:project_id/members/:id

  Removes the collaborator whose membership `id` names, and unlinks the
  credentials they own from the project. Answers 204.

  Needs admin on the project (`{:project_users, :remove_project_user}`) and is
  open to people only: the service account is refused 403, since a membership
  change is audited against a user. The owner, the caller's own membership, and
  in a sandbox an admin or owner of the parent project answer 409
  `protected_member`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MembershipJSON

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, actor} <- person(conn.assigns.current_resource),
         {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :remove_project_user},
             Request.param(conn, "id"),
             &Projects.fetch_project_user/2
           ),
         {:ok, _removed} <- Projects.remove_project_user(project_user, actor) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(%User{} = user), do: {:ok, user}
  defp person(_service_account), do: {:error, :forbidden}
end
