defmodule LightningWeb.API.SandboxJSON do
  @moduledoc """
  The sandboxes view. A sandbox is a project, so each one has the shape
  `LightningWeb.API.ProjectJSON` gives a project.
  """

  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.Router.Helpers, as: Routes

  def render("index.json", assigns),
    do: ProjectJSON.index(assigns, &project_url/2)

  def render("show.json", %{conn: conn, meta: meta} = assigns) do
    document =
      ProjectJSON.show(
        assigns,
        &project_url/2,
        project_url(conn, assigns.project)
      )

    if meta, do: Map.put(document, :meta, meta), else: document
  end

  defp project_url(conn, project),
    do: Routes.api_project_url(conn, :show, project)
end
