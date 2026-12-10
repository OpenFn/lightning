defmodule LightningWeb.API.ProjectMemberJSON do
  @moduledoc """
  The project members view. A member's `id` is their user id.
  """

  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  def index(%{page: page, project: project, conn: conn}) do
    %{
      data: Enum.map(page.entries, &member(conn, project, &1)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, %{})
    }
  end

  def show(%{member: member, project: project, conn: conn}) do
    resource = member(conn, project, member)
    %{data: resource, included: [], links: %{self: resource.links.self}}
  end

  @doc "One member as a resource object."
  def member(conn, project, project_user) do
    %{
      type: "project_members",
      id: project_user.user_id,
      attributes: %{
        email: project_user.user.email,
        first_name: project_user.user.first_name,
        last_name: project_user.user.last_name,
        role: project_user.role,
        failure_alert: project_user.failure_alert,
        digest: project_user.digest
      },
      relationships: %{},
      links: %{
        self:
          Routes.api_project_member_url(
            conn,
            :update,
            project.id,
            project_user.user_id
          )
      }
    }
  end
end
