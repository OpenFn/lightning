defmodule LightningWeb.API.V3.PromotionJSON do
  @moduledoc """
  The v3 view for `LightningWeb.API.PromotionController`: a `promotions`
  resource naming the sandbox and the parent, with the changes it lists.
  """

  def render("show.json", %{
        sandbox: sandbox,
        parent: parent,
        changes: changes,
        dry_run: dry_run
      }) do
    %{
      data: %{
        type: "promotions",
        attributes: %{
          dry_run: dry_run,
          changes:
            Enum.map(changes, &Map.take(&1, [:name, :change, :workflow_id]))
        },
        relationships: %{
          source: %{data: %{type: "projects", id: sandbox.id}},
          target: %{data: %{type: "projects", id: parent.id}}
        }
      }
    }
  end
end
