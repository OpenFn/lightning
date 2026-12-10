defmodule LightningWeb.API.HistoryExportJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  def render("index.json", %{page: page, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, %{})
    }
  end

  def render("show.json", %{export: export, conn: conn}) do
    %{data: resource(conn, export), included: [], links: %{self: self_url(conn)}}
  end

  defp resource(_conn, file) do
    url =
      "#{LightningWeb.Endpoint.url()}/api/projects/#{file.project_id}/history_exports/#{file.id}"

    completed? = file.status == :completed

    %{
      type: "history_exports",
      id: file.id,
      attributes: %{
        state: state(file.status),
        filename: if(completed? and file.path, do: Path.basename(file.path)),
        created_by_id: file.created_by_id,
        created_by_name: name(file.created_by),
        download_url: if(completed?, do: url <> "/download"),
        inserted_at: file.inserted_at,
        updated_at: file.updated_at
      },
      relationships: %{},
      links: %{self: url}
    }
  end

  defp state(status), do: to_string(status)

  defp name(%{first_name: first, last_name: last}),
    do: [first, last] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")

  defp name(_none), do: nil
end
