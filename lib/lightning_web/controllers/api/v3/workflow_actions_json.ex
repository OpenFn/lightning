defmodule LightningWeb.API.V3.WorkflowActionsJSON do
  @moduledoc """
  The v3 view of `LightningWeb.API.WorkflowActionsController`: a workflow with
  its jobs, triggers and edges, built by
  `LightningWeb.API.V3.WorkflowJSON.workflow/2`, or a workflow's YAML.
  """
  alias LightningWeb.API.V3.WorkflowJSON

  def show(%{workflow: workflow}),
    do: WorkflowJSON.document(workflow, [:triggers, :jobs, :edges])

  def yaml(%{workflow: workflow, yaml: yaml}) do
    %{
      data: %{
        type: "workflow-yaml",
        id: workflow.id,
        attributes: %{yaml: yaml},
        relationships: %{
          workflow: %{data: %{type: "workflows", id: workflow.id}}
        }
      }
    }
  end
end
