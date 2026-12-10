defmodule LightningWeb.API.PromotionRequestJSON do
  @moduledoc """
  The promotion requests view: one `promotion-requests` resource object.
  """

  def render("show.json", %{request: request, conn: conn}) do
    url =
      "#{LightningWeb.Endpoint.url()}/api/projects/#{request.sandbox_id}/promotion_requests/#{request.id}"

    _ = conn

    %{
      data: %{
        type: "promotion-requests",
        id: request.id,
        attributes: %{
          state: request.state,
          sandbox_id: request.sandbox_id,
          target_project_id: request.target_project_id,
          changes: request.changes,
          merged_at: request.merged_at,
          inserted_at: request.inserted_at
        },
        relationships: %{},
        links: %{self: url}
      },
      included: [],
      links: %{self: url}
    }
  end
end
