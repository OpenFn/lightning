defmodule LightningWeb.API.WorkflowsJSON do
  @moduledoc """
  The v2 workflows view: a list is `{"workflows": [...]}` and one workflow
  `{"workflow": {...}}`, each with its jobs, triggers and edges as stored.
  `LightningWeb.API.V3.WorkflowJSON` is v3's.
  """
  alias Lightning.Workflows.Workflow

  def render("index.json", %{page: page}),
    do: %{
      workflows: Enum.map(page.entries, fn {w, _enabled?} -> workflow(w) end)
    }

  @doc """
  A workflow as v2 shows it: its JSON fields but `state`.
  """
  def workflow(workflow),
    do: Map.take(workflow, Workflow.json_fields() -- [:state])
end
