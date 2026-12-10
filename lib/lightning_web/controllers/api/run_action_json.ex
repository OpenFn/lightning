defmodule LightningWeb.API.RunActionJSON do
  @moduledoc """
  A run a write answered with, cancelled or newly created by a retry, in the
  shape of `GET /api/runs/:id`, whose URL is its `self` link.
  """
  alias LightningWeb.Router.Helpers, as: Routes

  def show(%{run: run, conn: conn}) do
    "show.json"
    |> LightningWeb.API.RunJSON.render(%{run: run, conn: conn})
    |> put_in([:links, :self], Routes.api_run_url(conn, :show, run))
  end
end
