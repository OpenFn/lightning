defmodule LightningWeb.API.ProjectMemberJSON do
  @moduledoc """
  A project's members, as `project_members` resources whose id is the user's.
  """

  import LightningWeb.API.Helpers

  def index(%{page: page, project: project, conn: conn}) do
    %{
      data: Enum.map(page.entries, &member(&1, project.id, conn)),
      included: [],
      links: pagination_links(conn, page, %{})
    }
  end

  def show(%{member: member, conn: conn}) do
    %{
      data: member(member, member.project_id, conn),
      included: []
    }
  end

  @doc "One membership, with its user loaded, as a resource object."
  def member(project_user, project_id, conn) do
    user = project_user.user

    %{
      type: "project_members",
      id: user.id,
      attributes: %{
        email: user.email,
        first_name: user.first_name,
        last_name: user.last_name,
        role: project_user.role,
        failure_alert: project_user.failure_alert,
        digest: project_user.digest
      },
      relationships: %{},
      links: %{
        self:
          url(
            conn,
            "/api/projects/#{project_id}/members/#{user.id}"
          )
      }
    }
  end

  defp url(conn, path), do: Phoenix.VerifiedRoutes.unverified_url(conn, path)
end
