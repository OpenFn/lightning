defmodule LightningWeb.API.DataclipJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  @fields ~w(name type project_id wiped_at inserted_at updated_at body)a

  def render("show.json", %{dataclip: dataclip, conn: conn}) do
    %{
      data: %{
        type: "dataclips",
        id: dataclip.id,
        attributes: Map.take(dataclip, @fields),
        relationships: %{},
        links: %{self: self_url(conn)}
      },
      included: [],
      links: %{self: self_url(conn)}
    }
  end
end
