defmodule LightningWeb.API.V3.PromotionRequestJSON do
  @moduledoc """
  The v3 view of a promotion request: one `promotion-requests` resource
  document. `changes` lists what the sandbox changes against its parent while
  the request is open, and is empty once it is merged.
  """
  def render("show.json", %{request: request, changes: changes}) do
    %{
      data: %{
        type: "promotion-requests",
        id: request.id,
        attributes: %{
          state: request.state,
          changes: changes,
          merged_at: request.merged_at,
          inserted_at: request.inserted_at,
          updated_at: request.updated_at
        },
        relationships: %{
          sandbox: %{data: %{type: "projects", id: request.sandbox_id}},
          parent: %{data: %{type: "projects", id: request.parent_id}},
          created_by: user(request.created_by_id),
          merged_by: user(request.merged_by_id)
        }
      }
    }
  end

  defp user(nil), do: %{data: nil}
  defp user(id), do: %{data: %{type: "users", id: id}}
end
