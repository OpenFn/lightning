defmodule LightningWeb.API.CollectionController do
  @moduledoc """
  Writes and reads a project's collection by id.
  `LightningWeb.CollectionsController` serves the items inside it.

      GET /api/projects/:project_id/collections/:id
      PUT /api/projects/:project_id/collections/:id  {"name": "patients"}
      DELETE /api/projects/:project_id/collections/:id
      GET /api/projects/:project_id/collections
      GET /api/collections

  `GET` and `PUT` on one collection answer
  `{"data": {"id", "project_id", "name"}}`. The lists are paged, take `sort`
  (`name`, the default, or `byte_size_sum`, `-` for descending), and give each
  collection `byte_size_sum` too; the instance-wide list adds `project_name`.

  A project's owners and admins manage its collections. Superusers and the
  service account manage every project's, and only they may list every
  collection on the instance.
  """
  use LightningWeb, :controller

  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Projects.Project
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:collections, :manage_collection}
       when action in [:show, :update, :delete, :project_index]

  plug AuthorizeAction,
       {:collections, :administer_collections}
       when action == :index

  @accepted [:id, :name]
  @manage_collection [
    {:collections, :manage_collection},
    {:collections, :administer_collections}
  ]
  @sorts ~w(name -name byte_size_sum -byte_size_sum)

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with :ok <-
           Lightning.Policies.Permissions.permit(
             :collections,
             :administer_collections,
             conn.assigns.scope,
             nil
           ),
         {:ok, sort} <- sort(params) do
      page = Collections.paginate_collections([sort: sort], Filters.page(params))
      render_page(conn, page, sort, true)
    end
  end

  @spec project_index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def project_index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @manage_collection
           ),
         {:ok, sort} <- sort(params) do
      page =
        Collections.paginate_collections(
          [sort: sort, project_id: project.id],
          Filters.page(params)
        )

      render_page(conn, page, sort, false)
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, collection} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @manage_collection,
             Request.param(conn, "id"),
             &Collections.get_collection_for_project/2
           ),
         {:ok, _collection} <-
           Collections.delete_collection(
             collection,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp sort(%{"sort" => sort}) when sort in @sorts, do: {:ok, sort}

  defp sort(%{"sort" => _sort}),
    do:
      {:error,
       Problem.new(:invalid_parameter,
         errors: [
           Errors.entry({:parameter, "sort"}, {"is invalid", code: :invalid})
         ]
       )}

  defp sort(_params), do: {:ok, "name"}

  defp render_page(conn, page, sort, with_project_name?) do
    filters = if sort == "name", do: %{}, else: %{sort: sort}

    json(conn, %{
      data:
        Enum.map(page.entries, fn collection ->
          collection
          |> Map.take([:id, :project_id, :name, :byte_size_sum])
          |> then(fn data ->
            if with_project_name?,
              do: Map.put(data, :project_name, collection.project.name),
              else: data
          end)
        end),
      links: LightningWeb.API.Helpers.pagination_links(conn, page, filters)
    })
  end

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
    body = conn.body_params

    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @manage_collection
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- update_target(id, project),
         {:ok, entries} <- Request.check(conn, id, @accepted) do
      attrs = %{"name" => body["name"]}

      case target do
        :new -> create(conn, project, id, attrs, entries)
        collection -> rename(conn, collection, attrs, entries)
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

  defp create(conn, project, id, attrs, entries) do
    attrs = Map.put(attrs, "project_id", project.id)

    changeset = Collection.changeset(%Collection{id: id}, attrs)

    with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)) do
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
            else: {:error, changeset}

        error ->
          error
      end
    end
  end

  defp rename(conn, collection, attrs, entries) do
    changeset = Collection.rename_changeset(collection, attrs)

    with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
         {:ok, collection} <-
           Collections.update_collection(
             collection,
             attrs,
             conn.assigns.current_resource
           ) do
      render_collection(conn, collection)
    end
  end

  defp render_collection(conn, collection) do
    json(conn, %{data: Map.take(collection, [:id, :project_id, :name])})
  end
end
