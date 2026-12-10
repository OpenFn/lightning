defmodule LightningWeb.API.DataclipJSON do
  @moduledoc false

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(name type project_id wiped_at inserted_at updated_at)a

  def show(%{dataclip: dataclip, body: body, conn: conn}) do
    url = Routes.api_dataclip_url(conn, :show, dataclip)

    %{
      data: %{
        type: "dataclips",
        id: dataclip.id,
        attributes: dataclip |> Map.take(@fields) |> Map.put(:body, body),
        relationships: %{},
        links: %{self: url}
      },
      included: [],
      links: %{self: url}
    }
  end
end
