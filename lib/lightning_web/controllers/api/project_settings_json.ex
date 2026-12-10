defmodule LightningWeb.API.ProjectSettingsJSON do
  @moduledoc """
  A project as `LightningWeb.API.ProjectJSON` shows it, with its settings among
  its attributes, for the routes that set them.
  """
  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.Router.Helpers, as: Routes

  import LightningWeb.API.Helpers, only: [self_url: 1]

  @settings ~w(concurrency history_retention_period dataclip_retention_period
    allow_support_access parent_id scheduled_deletion)a

  def render("show.json", %{conn: conn, project: project} = assigns) do
    url = &Routes.api_project_url(&1, :show, &2)
    document = ProjectJSON.show(assigns, url, self_url(conn))

    update_in(document, [:data, :attributes], fn attributes ->
      Map.merge(attributes, Map.take(project, @settings))
    end)
  end
end
