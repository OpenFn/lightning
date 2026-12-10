defmodule LightningWeb.API.ManualRunJSON do
  @moduledoc """
  The work order a manual run started, in the shape of
  `GET /api/work_orders/:id`, whose URL is its `self` link.
  """
  alias LightningWeb.Router.Helpers, as: Routes

  def show(%{work_order: work_order, conn: conn}) do
    url = Routes.api_work_orders_url(conn, :show, work_order)

    "show.json"
    |> LightningWeb.API.WorkOrdersJSON.render(%{
      work_order: work_order,
      conn: conn
    })
    |> put_in([:links, :self], url)
  end
end
