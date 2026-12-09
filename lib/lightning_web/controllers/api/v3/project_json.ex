defmodule LightningWeb.API.V3.ProjectJSON do
  @moduledoc """
  The v3 projects view: v2's documents, with every project linked at its
  `/api/v3` URL and each included workflow the whole record the v3 workflow
  list gives, from `LightningWeb.API.V3.WorkflowJSON.workflow/2`. A single project's document links to the project, not to
  the request, since a `POST` names the collection.
  """
  use LightningWeb, :verified_routes

  alias LightningWeb.API.ProjectJSON

  def render("index.json", assigns),
    do:
      ProjectJSON.index(
        assigns,
        &project_url/2,
        &LightningWeb.API.V3.WorkflowJSON.workflow(&1, [])
      )

  def render("show.json", %{conn: conn, project: project} = assigns),
    do: ProjectJSON.show(assigns, &project_url/2, project_url(conn, project))

  defp project_url(conn, project), do: url(conn, ~p"/api/v3/projects/#{project}")
end
