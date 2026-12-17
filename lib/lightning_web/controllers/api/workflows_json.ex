defmodule LightningWeb.API.WorkflowsJSON do
  @moduledoc """
  The workflows view: a list is `{"workflows": [...]}` and one workflow
  `{"workflow": {...}}`, each with its jobs, triggers and edges as stored.
  From `2026-12-01` the list answers with `LightningWeb.API.WorkflowsJSONAPI`
  instead.
  """
  alias Lightning.Workflows.Workflow

  def render("index.json", %{page: page}),
    do: %{workflows: Enum.map(page.entries, &workflow/1)}

  def render("show.json", %{workflow: workflow}),
    do: %{workflow: workflow(workflow)}

  @doc """
  A workflow in this shape: its JSON fields but `state`.
  """
  def workflow(workflow),
    do: Map.take(workflow, Workflow.json_fields() -- [:state])
end
