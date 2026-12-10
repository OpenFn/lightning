defmodule LightningWeb.API.CollectionController do
  @moduledoc """
  Writes and reads a project's collection by id.
  `LightningWeb.CollectionsController` serves the items inside it.

      GET /api/projects/:project_id/collections/:id
      PUT /api/projects/:project_id/collections/:id  {"name": "patients"}

  Both answer `{"data": {"id", "project_id", "name"}}`.

  On `/api/v3` the same routes take and answer a resource document of type
  `collections`: `PUT` takes `{"data": {"type": "collections", "attributes":
  {"name": ...}}}` and answers `{"data": {"type", "id", "attributes": {"name"},
  "relationships": {"project"}}}`. Renaming a collection is a `PUT` on its id
  with the new name; its items stay.
  """
  use LightningWeb, :controller

  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Projects.Project
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.CollectionJSON

  plug AuthorizeAction,
       {:collections, :manage_collection}
       when action in [:show, :update]

  @accepted [:name]
  @manage_collection {:collections, :manage_collection}

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, collection} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @manage_collection,
             Request.param(conn, "id"),
             &Collections.get_collection_for_project/2
           ) do
      render_collection(conn, collection)
    end
  end

  @doc """
  Creates the collection under the path's id in the project, or renames the
  project's collection that has it, keeping its items.

  An id held by another project's collection answers 409 `id_taken` to anyone
  permitted on the path's project, whether or not they can see the holder,
  since Lightning never moves a collection between projects. A refused body
  answers one 422 with its keys and the collection's fields together, before
  the plan limit is asked.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @manage_collection
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- update_target(id, project),
         {:ok, body} <-
           Request.document(conn, "collections", id: id, attributes: @accepted) do
      %{entries: entries, attributes_under: under} = body
      attrs = %{"name" => body.attributes["name"]}

      case target do
        :new -> create(conn, project, id, attrs, entries, under)
        collection -> rename(conn, collection, attrs, entries, under)
      end
    end
  end

  defp update_target(id, %Project{id: project_id}) do
    case Collections.get_collection_by_id(id) do
      nil -> {:ok, :new}
      %Collection{project_id: ^project_id} = collection -> {:ok, collection}
      %Collection{} -> {:error, :id_taken}
    end
  end

  defp create(conn, project, id, attrs, entries, under) do
    attrs = Map.put(attrs, "project_id", project.id)

    changeset = Collection.changeset(%Collection{id: id}, attrs)

    with :ok <-
           Errors.refuse(
             entries ++ Errors.from_changeset(changeset, %{}, under: under)
           ) do
      case Collections.create_collection(
             attrs,
             conn.assigns.current_resource,
             id: id
           ) do
        {:ok, collection} ->
          conn |> put_status(:created) |> render_collection(collection)

        # Someone else created it since the lookup. Rerun the request so it
        # meets that collection.
        {:error, %Ecto.Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: update(conn, conn.params),
            else: {:error, Errors.problem(changeset, %{}, under: under)}

        error ->
          error
      end
    end
  end

  defp rename(conn, collection, attrs, entries, under) do
    changeset = Collection.rename_changeset(collection, attrs)

    with :ok <-
           Errors.refuse(
             entries ++ Errors.from_changeset(changeset, %{}, under: under)
           ),
         {:ok, collection} <-
           Collections.update_collection(
             collection,
             attrs,
             conn.assigns.current_resource
           ) do
      render_collection(conn, collection)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: under)}

      error ->
        error
    end
  end

  defp render_collection(conn, collection),
    do: render(conn, "show.json", collection: collection, conn: conn)
end
