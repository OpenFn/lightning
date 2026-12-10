defmodule LightningWeb.API.V3.DataclipJSON do
  @moduledoc """
  The v3 dataclips view. A dataclip carries its body as an object; once it
  has been wiped, `wiped_at` is set and `body` is `null`.
  """
  use LightningWeb, :verified_routes

  @fields ~w(name type project_id wiped_at inserted_at updated_at)a

  def render("show.json", %{dataclip: dataclip, body: body, conn: conn}) do
    self = url(conn, ~p"/api/v3/dataclips/#{dataclip.id}")

    %{
      data: %{
        type: "dataclips",
        id: dataclip.id,
        attributes: dataclip |> Map.take(@fields) |> Map.put(:body, body),
        relationships: %{},
        links: %{self: self}
      },
      included: [],
      links: %{self: self}
    }
  end
end
