defmodule LightningWeb.API.V3.MergeJSON do
  @moduledoc """
  The v3 view of a sandbox merge: the target project, as
  `LightningWeb.API.V3.ProjectJSON` shows it, with the merged sandbox's
  `scheduled_deletion` in `meta`.
  """
  alias LightningWeb.API.V3.ProjectJSON

  def render("show.json", %{project: project, sandbox: sandbox, conn: conn}) do
    "show.json"
    |> ProjectJSON.render(%{
      project: Lightning.Projects.get_project_with_users!(project.id),
      conn: conn
    })
    |> Map.put(:meta, %{
      sandbox: %{id: sandbox.id, scheduled_deletion: sandbox.scheduled_deletion}
    })
  end
end
