defmodule LightningWeb.API.SandboxJSON do
  @moduledoc """
  The sandboxes view. A sandbox is a project, so a list of them is a page of
  projects in the shape of `GET /api/projects`.
  """
  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.Router.Helpers, as: Routes

  def index(assigns), do: ProjectJSON.index(assigns, &project_url/2)

  def merge_preview(%{preview: preview, target: target}) do
    %{
      target_project_id: target.id,
      workflows: preview.workflows,
      credentials:
        Enum.map(
          preview.credentials,
          &%{credential_id: &1.credential_id, name: &1.name}
        ),
      collections: Enum.map(preview.collections, &%{name: &1})
    }
  end

  def merge(%{conn: conn, scheduled?: scheduled?, diverged: diverged} = assigns) do
    assigns
    |> ProjectJSON.show(&project_url/2, project_url(conn, assigns.project))
    |> Map.put(:meta, %{
      sandbox_scheduled_for_deletion: scheduled?,
      diverged_workflows: diverged
    })
  end

  def promotion(
        %{conn: conn, preview: preview, scheduled?: scheduled?} = assigns
      ) do
    assigns
    |> ProjectJSON.show(&project_url/2, project_url(conn, assigns.project))
    |> Map.put(:meta, %{
      sandbox_scheduled_for_deletion: scheduled?,
      changes: Enum.reject(preview.workflows, &(&1.change == :unchanged)),
      credentials:
        Enum.map(
          preview.credentials,
          &%{credential_id: &1.credential_id, name: &1.name}
        ),
      collections: Enum.map(preview.collections, &%{name: &1})
    })
  end

  defp project_url(conn, project),
    do: Routes.api_project_url(conn, :show, project)
end
