defmodule LightningWeb.API.V3.SandboxJSON do
  @moduledoc """
  The v3 view of `LightningWeb.API.SandboxController`: the project a merge
  landed in, as `LightningWeb.API.V3.ProjectJSON` shows a project, and a
  sandbox's promotion preview.
  """
  alias Lightning.Projects
  alias LightningWeb.API.V3.ProjectJSON

  def project(%{project: project, conn: conn} = assigns) do
    document =
      ProjectJSON.render("show.json", %{
        conn: conn,
        project: Projects.get_project_with_users!(project.id)
      })

    case assigns[:changes] do
      nil -> document
      changes -> Map.put(document, :meta, %{promoted: changes(changes)})
    end
  end

  def promotion(%{sandbox: sandbox, changes: changes}) do
    %{
      data: %{
        type: "sandbox-promotions",
        id: sandbox.id,
        attributes: changes(changes),
        relationships: %{
          sandbox: %{data: %{type: "projects", id: sandbox.id}},
          parent: %{data: %{type: "projects", id: changes.parent.id}}
        }
      }
    }
  end

  defp changes(changes) do
    %{
      workflows: Map.take(changes, [:added, :removed, :changed]),
      collections: %{added: changes.collections}
    }
  end
end
