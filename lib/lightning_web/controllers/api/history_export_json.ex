defmodule LightningWeb.API.HistoryExportJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  def render("index.json", %{page: page, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: %{
        total_entries: page.total_entries,
        total_pages: page.total_pages,
        page_number: page.page_number,
        page_size: page.page_size
      },
      links: pagination_links(conn, page, %{})
    }
  end

  def render("show.json", %{export: export, conn: conn}) do
    %{
      data: resource(conn, export),
      included: [],
      links: %{self: url(conn, export)}
    }
  end

  defp resource(conn, export) do
    completed? = export.status == :completed and is_binary(export.path)

    %{
      type: "history_exports",
      id: export.id,
      attributes: %{
        state: export.status,
        filename: if(completed?, do: Path.basename(export.path)),
        created_by_id: export.created_by_id,
        created_by_name: name(export.created_by),
        download_url: if(completed?, do: url(conn, export) <> "/download"),
        inserted_at: export.inserted_at,
        updated_at: export.updated_at
      },
      relationships: %{},
      links: %{self: url(conn, export)}
    }
  end

  defp name(%{first_name: first, last_name: last}),
    do: [first, last] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")

  defp name(_none), do: nil

  defp url(conn, export),
    do:
      LightningWeb.Router.Helpers.url(conn) <>
        "/api/projects/#{export.project_id}/history_exports/#{export.id}"
end
