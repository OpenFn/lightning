defmodule LightningWeb.API.ProjectSettingsJSON do
  @moduledoc """
  The views of `LightningWeb.API.ProjectSettingsController`: a project, as
  `GET /api/projects/:id` shows it, and one member, as the member list in the
  spec shows an entry.
  """

  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.Router.Helpers, as: Routes

  def render("show.json", %{project: project, conn: conn} = assigns) do
    ProjectJSON.show(
      assigns,
      &Routes.api_project_url(&1, :show, &2),
      Routes.api_project_url(conn, :show, project)
    )
  end

  def render("member.json", %{project_user: project_user, conn: conn}) do
    url =
      LightningWeb.Endpoint.url() <>
        "/api/projects/#{project_user.project_id}/members/#{project_user.user_id}"

    %{
      data: %{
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
        links: %{self: url}
      },
      included: [],
      links: %{self: Phoenix.Controller.current_url(conn)}
    }
  end
end
