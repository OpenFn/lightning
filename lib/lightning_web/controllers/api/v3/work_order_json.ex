defmodule LightningWeb.API.V3.WorkOrderJSON do
  @moduledoc """
  The v3 work orders view: a work order linked at its v2 URL, the only place
  a single work order can be read, with the workflow it belongs to and its
  input.
  """
  use LightningWeb, :verified_routes

  @fields ~w(state last_activity inserted_at updated_at workflow_id dataclip_id)a

  def render("show.json", %{work_order: work_order, conn: conn}) do
    self = url(conn, ~p"/api/work_orders/#{work_order.id}")

    %{
      data: %{
        type: "work_orders",
        id: work_order.id,
        attributes: Map.take(work_order, @fields),
        relationships: %{},
        links: %{self: self}
      },
      included: [],
      links: %{self: self}
    }
  end
end
