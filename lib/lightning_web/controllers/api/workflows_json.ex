defmodule LightningWeb.API.WorkflowsJSON do
  @moduledoc """
  The workflows view: a list is `{"workflows": [...]}` and one workflow
  `{"workflow": {...}}`, each with its jobs, triggers and edges as stored.
  From `2027-03-31` the list answers with `LightningWeb.API.WorkflowsJSONAPI`
  instead.
  """
  alias Lightning.Workflows.Workflow

  def render("index.json", %{page: page}),
    do: %{workflows: Enum.map(page.entries, &workflow/1)}

  @doc """
  A workflow in this shape: its JSON fields but `state`.
  """
  def workflow(workflow),
    do: Map.take(workflow, Workflow.json_fields() -- [:state])
end
