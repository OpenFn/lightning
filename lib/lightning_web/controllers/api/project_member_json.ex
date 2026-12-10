defmodule LightningWeb.API.ProjectMemberJSON do
  @moduledoc """
  One project member: their user id as the resource id, their name, email and
  role, and the notifications they get for the project.
  """
  use LightningWeb, :verified_routes

  def render("show.json", %{
        project_user: project_user,
        project: project,
        conn: conn
      }) do
    %{
      data: member(project_user, project),
      included: [],
      links: %{self: LightningWeb.API.Helpers.self_url(conn)}
    }
  end

  def member(project_user, project) do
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
      links: %{self: url(~p"/api/projects/#{project.id}/members/#{user.id}")}
    }
  end
end
