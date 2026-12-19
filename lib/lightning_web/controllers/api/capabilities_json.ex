defmodule LightningWeb.API.CapabilitiesJSON do
  @moduledoc """
  The `capabilities` resource: one per Lightning, so its id is fixed.
  """
  use LightningWeb, :verified_routes

  def render("show.json", %{capabilities: capabilities, conn: conn}) do
    self = url(conn, ~p"/api/capabilities")

    %{
      data: %{
        type: "capabilities",
        id: "lightning",
        attributes: capabilities,
        links: %{self: self}
      },
      links: %{self: self}
    }
  end
end
