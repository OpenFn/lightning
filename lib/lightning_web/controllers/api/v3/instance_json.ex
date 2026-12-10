defmodule LightningWeb.API.V3.InstanceJSON do
  @moduledoc """
  The instance, as `GET /api/v3/instance` shows it to anyone.
  """
  use LightningWeb, :verified_routes

  def render("show.json", %{instance: instance}) do
    self = url(LightningWeb.Endpoint, ~p"/api/v3/instance")

    %{
      data: %{type: "instances", attributes: instance, links: %{self: self}},
      links: %{self: self}
    }
  end
end
