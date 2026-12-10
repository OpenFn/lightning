defmodule LightningWeb.API.V3.CollectionJSON do
  @moduledoc """
  The v3 collection view: one `collections` resource document, linked at its
  `/api/v3` URL.
  """
  use LightningWeb, :verified_routes

  alias LightningWeb.API.CollectionJSON

  def show(%{collection: collection, conn: conn}) do
    %{
      data: CollectionJSON.collection(collection),
      links: %{
        self:
          url(
            conn,
            ~p"/api/v3/projects/#{collection.project_id}/collections/#{collection.id}"
          )
      }
    }
  end
end
