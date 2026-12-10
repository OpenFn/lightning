defmodule LightningWeb.API.CollectionJSON do
  @moduledoc """
  The v2 collection view: a flat `{"data": {"id", "project_id", "name"}}`.
  """

  def show(%{collection: collection}),
    do: %{data: Map.take(collection, [:id, :project_id, :name])}

  @doc """
  A `collections` resource object, as every v3 response shows a collection.
  """
  def collection(collection) do
    %{
      type: "collections",
      id: collection.id,
      attributes: %{name: collection.name},
      relationships: %{
        project: %{data: %{type: "projects", id: collection.project_id}}
      }
    }
  end
end
