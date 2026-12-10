defmodule LightningWeb.API.ProjectSettingsJSON do
  @moduledoc """
  The views of `LightningWeb.API.ProjectSettingsController`: a project, in the
  shape `GET /api/projects/:id` gives, and one member with their own
  notification preferences.
  """

  alias LightningWeb.API.ProjectJSON

  def render("show.json", assigns), do: ProjectJSON.render("show.json", assigns)

  def render("member.json", %{project: project, member: member}) do
    url =
      "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members/#{member.user_id}"

    %{
      data: %{
        type: "project_members",
        id: member.user_id,
        attributes: %{
          email: member.user.email,
          first_name: member.user.first_name,
          last_name: member.user.last_name,
          role: member.role,
          failure_alert: member.failure_alert,
          digest: member.digest
        },
        relationships: %{},
        links: %{self: url}
      },
      included: [],
      links: %{self: url <> "/notifications"}
    }
  end
end
