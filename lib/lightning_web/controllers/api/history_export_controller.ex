defmodule LightningWeb.API.HistoryExportController do
  @moduledoc """
  History exports: a zip of a project's work orders with their inputs,
  outputs and logs, built in the background.

      POST /api/projects/:project_id/history_exports
      GET  /api/projects/:project_id/history_exports
      GET  /api/projects/:project_id/history_exports/:id
      GET  /api/projects/:project_id/history_exports/:id/download

  Owners, admins and editors may ask for one; Lightning emails the requester
  when it is ready. Any collaborator, viewers included, may list, read and
  download them. Personal access tokens only.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias Lightning.Projects
  alias Lightning.Storage.ProjectFileDefinition
  alias Lightning.WorkOrders.SearchParams
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.People
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.WorkOrderSelection

  action_fallback FallbackController

  @search_fields Map.new(~w(id body log dataclip_name)a, &{to_string(&1), &1})
  @states Map.new(Lightning.WorkOrder.states(), &{to_string(&1), &1})

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :run_workflow}
       when action == :create

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show, :download]

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- People.only(scope),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :run_workflow}
           ),
         {:ok, {:filter, filters}, _extras} <-
           WorkOrderSelection.read(conn, scope, [], ids?: false),
         {:ok, search_params} <- search_params(filters),
         {:ok, %{project_file: file}} <-
           Invocation.export_workorders(project, scope.actor, search_params),
         {:ok, file} <-
           Projects.get_project_file_for_project(project.id, file.id) do
      conn
      |> put_status(:accepted)
      |> render("show.json", export: file, conn: conn)
    end
  end

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with :ok <- People.only(conn.assigns.scope),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page = Projects.paginate_project_files(project, Filters.page(params))
      render(conn, "index.json", page: page, conn: conn)
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with :ok <- People.only(conn.assigns.scope),
         {:ok, file} <- fetch(conn) do
      render(conn, "show.json", export: file, conn: conn)
    end
  end

  # sobelow_skip ["Traversal.SendDownload"]
  # The path is made by the storage from system UUIDs only.
  @spec download(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def download(conn, _params) do
    with :ok <- People.only(conn.assigns.scope),
         {:ok, file} <- fetch(conn),
         :ok <- completed(file),
         {:ok, file_url} <- ProjectFileDefinition.get_url(file) do
      case URI.parse(file_url) do
        %{scheme: "file", path: path} -> send_download(conn, {:file, path})
        _http_url -> redirect(conn, external: file_url)
      end
    end
  end

  defp fetch(conn) do
    Target.in_project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      {:project_users, :access_project},
      Request.param(conn, "id"),
      &Projects.get_project_file_for_project/2
    )
  end

  # An export that isn't built yet has nothing to download.
  defp completed(%{status: :completed}), do: :ok
  defp completed(_file), do: {:error, :not_found}

  # The list endpoint's filters as the History page's search, which the
  # export worker reads. A filter the search can't express is refused.
  defp search_params(filters) do
    unsupported =
      for {key, _value} <- filters,
          key in [:updated_after, :updated_before, :sort] or
            (key == :id and length(filters.id) > 1),
          do:
            Errors.entry(
              ["filter", Atom.to_string(key)],
              {"can't be used to export history", code: :not_supported}
            )

    case unsupported do
      [] ->
        {:ok,
         %SearchParams{
           status: Enum.map(filters[:state] || [], &Map.fetch!(@states, &1)),
           workflow_id: filters[:workflow_id],
           workorder_id: List.first(filters[:id] || []),
           wo_date_after: filters[:inserted_after],
           wo_date_before: filters[:inserted_before],
           date_after: filters[:last_activity_after],
           date_before: filters[:last_activity_before],
           search_term: filters[:search],
           search_fields:
             Enum.map(
               filters[:search_fields] || ~w(id body log dataclip_name),
               &Map.fetch!(@search_fields, &1)
             )
         }}

      entries ->
        Errors.refuse(entries)
    end
  end
end
