defmodule LightningWeb.API.V3.WorkflowHealthJSON do
  @moduledoc """
  The v3 view for a project's and a workflow's health.

  The health answers are counts, not resources, so v3 sends them as v2 does:
  the maps `Lightning.Workflows.Stats` returns, each with its `window`. The
  controller answers with `json/2`; this view marks a v3 answer as v3's, and is
  where a v3-only shape would go.
  """
end
