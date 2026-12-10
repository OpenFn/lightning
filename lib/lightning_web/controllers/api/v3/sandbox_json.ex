defmodule LightningWeb.API.V3.SandboxJSON do
  @moduledoc """
  The v3 view for a sandbox's changes, merges and promotions. Each workflow
  is a `workflow-changes` resource object: the workflow's `name`, its `change`
  and whether the target `diverged` on it.
  """

  def render("changes.json", %{target: target, workflows: workflows}) do
    %{
      data: Enum.map(workflows, &change/1),
      meta: %{
        target_id: target.id,
        diverged: Enum.any?(workflows, & &1.diverged)
      }
    }
  end

  def render("merge.json", %{merged: merged}) do
    %{
      data: Enum.map(merged.workflows, &change/1),
      meta: %{
        target_id: merged.target.id,
        sandbox_scheduled_deletion: merged.sandbox.scheduled_deletion
      }
    }
  end

  def render("promotion.json", %{promoted: promoted}) do
    %{
      data: Enum.map(promoted.workflows, &change/1),
      meta: %{target_id: promoted.target.id}
    }
  end

  defp change(entry) do
    %{
      type: "workflow-changes",
      id: entry.id,
      attributes: %{
        name: entry.name,
        change: entry.change,
        diverged: entry.diverged
      }
    }
  end
end
