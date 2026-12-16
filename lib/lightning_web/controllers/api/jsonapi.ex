defmodule LightningWeb.API.JSONAPI do
  @moduledoc """
  Builders for the API's JSON:API documents: page links and `meta`, a
  resource's `relationships`, and a compound document's `included`.
  """
  alias LightningWeb.Router.Helpers, as: Routes

  @doc """
  The page's links, `self` included, carrying the filters the controller
  applied, as cast, and the page and page size Scrivener applied, and nothing
  else from the request. A filter the path already names, such as a nested
  route's `project_id`, is left out.
  """
  def pagination_links(conn, page, filters) do
    query =
      filters
      |> Map.new(fn {key, value} ->
        {Atom.to_string(key), query_value(value)}
      end)
      |> Map.drop(Map.keys(conn.path_params))

    %{
      self: page_url(conn, query, page, page.page_number),
      first: page_url(conn, query, page, 1),
      last: page_url(conn, query, page, page.total_pages),
      next:
        if(page.page_number < page.total_pages,
          do: page_url(conn, query, page, page.page_number + 1)
        ),
      prev:
        if(page.page_number > 1,
          do: page_url(conn, query, page, page.page_number - 1)
        )
    }
  end

  defp page_url(conn, query, page, number) do
    query
    |> Map.merge(%{"page" => number, "page_size" => page.page_size})
    |> url_with(conn)
  end

  defp query_value(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp query_value(values) when is_list(values), do: Enum.join(values, ",")
  defp query_value(value), do: value

  @doc """
  A list page's `meta`: its total entries and pages, and the page number and
  size applied.
  """
  def page_meta(page),
    do: Map.take(page, [:total_entries, :total_pages, :page_number, :page_size])

  @doc """
  A resource's `relationships`, one for each name in `include` whose records
  were loaded. `related` takes a name and answers the related resource objects,
  a list or one or `nil`, or `:not_loaded`, which leaves that relationship out:
  absent means not loaded, never empty.
  """
  def relationships(include, related) do
    for name <- include,
        records <- [related.(name)],
        records != :not_loaded,
        into: %{},
        do: {name, relationship(records)}
  end

  @doc """
  A relationship object for related resource objects: their identifiers.
  """
  def relationship(records) when is_list(records),
    do: %{data: Enum.map(records, &identifier/1)}

  def relationship(nil), do: %{data: nil}
  def relationship(record), do: %{data: identifier(record)}

  @doc """
  A compound document's top-level `included`: each resource object once by
  `type` and `id`, the first seen kept.
  """
  def included(records) do
    records
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(&{&1.type, &1.id})
  end

  defp identifier(%{type: type, id: id}), do: %{type: type, id: id}

  @doc """
  The request's URL without its query string, a single resource's `self`.
  """
  def self_url(conn), do: Routes.url(conn) <> conn.request_path

  defp url_with(query, conn) do
    %URI{} = uri = URI.new!(self_url(conn))

    %{uri | query: Plug.Conn.Query.encode(query)}
    |> URI.to_string()
  end
end
