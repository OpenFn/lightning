defmodule LightningWeb.API.V3.HealthJSON do
  @moduledoc """
  The v3 view for `LightningWeb.API.WorkflowHealthController`.

  Health answers are aggregates, not resources, so v3 sends the same plain
  objects v2's cookie routes send: there is no record to give a `type` and an
  `id`. The view exists so the version is chosen in one place, as for every
  other v3 controller.
  """
end
