defmodule LightningWeb.API.ProjectMemberJSON do
  @moduledoc """
  The project members view. A member's `id` is their user id, and their
  attributes are their name, email, role in the project and the notifications
  they get for it.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  def index(%{page: page, project: project, conn: conn}) do
    %{
      data: Enum.map(page.entries, &member(conn, project, &1)),
      included: [],
      links: pagination_links(conn, page, %{})
    }
  end

  def show(%{member: member, project: project, conn: conn}) do
    resource = member(conn, project, member)

    %{data: resource, included: [], links: %{self: resource.links.self}}
  end

  @doc """
  One `project_members` resource object.
  """
  def member(conn, project, project_user) do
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
        self: url(conn, ~p"/api/projects/#{project}/members/#{user.id}")
      }
    }
  end
end
