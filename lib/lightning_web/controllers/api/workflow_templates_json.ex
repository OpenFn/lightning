defmodule LightningWeb.API.WorkflowTemplatesJSON do
  @moduledoc """
  Workflow templates: a list is `{"data": [...], "links": {...}}` and one
  template `{"template": {...}}`.
  """
  alias LightningWeb.API.Helpers

  def index(%{page: page, conn: conn, filters: filters}) do
    %{
      data: Enum.map(page.entries, &template/1),
      links: Helpers.pagination_links(conn, page, filters)
    }
  end

  @doc """
  A template's fields, its YAML as `code`.
  """
  def template(template) do
    Map.take(template, [
      :id,
      :name,
      :description,
      :tags,
      :workflow_id,
      :code,
      :inserted_at,
      :updated_at
    ])
  end
end
