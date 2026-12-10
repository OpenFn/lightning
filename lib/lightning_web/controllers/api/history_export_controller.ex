defmodule LightningWeb.API.HistoryExportController do
  @moduledoc """
  History exports: zips of a project's work orders, with their inputs, outputs
  and logs, built in the background. The person who asks is emailed when it is
  ready, and any member of the project can list, get and download it.

      POST /api/projects/:project_id/history_exports
      GET  /api/projects/:project_id/history_exports
      GET  /api/projects/:project_id/history_exports/:id
      GET  /api/projects/:project_id/history_exports/:id/download
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias Lightning.Projects
  alias Lightning.Projects.File, as: ProjectFile
  alias LightningWeb.API.BulkSelection
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :run_workflow}
       when action == :create

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show, :download]

  # Filters the History page, which builds the export, can't express.
  @unsupported_filters [:id, :updated_after, :updated_before]

  @doc """
  Asks for an export of the work orders `filter` matches, every one when it
  is left out, to a person who may run workflows in the project (owner,
  admin, editor). Answers 202 with the export, `enqueued`.
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- Target.person(scope),
         {:ok, project} <- project(conn, {:project_users, :run_workflow}),
         {:ok, selection, entries} <-
           BulkSelection.read(conn, scope, [:filter], required: false),
         :ok <- Errors.refuse(entries ++ unsupported(selection)),
         {:filter, filters} = selection,
         {:ok, export} <-
           Invocation.export_history(project, scope.actor, filters) do
      conn
      |> put_status(:accepted)
      |> render("show.json", export: export, conn: conn)
    end
  end

  @doc "A page of the project's exports, newest first, to any member."
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with :ok <- Target.person(conn.assigns.scope),
         {:ok, project} <- project(conn, {:project_users, :access_project}) do
      page = Projects.paginate_project_files(project, Filters.page(params))
      render(conn, "index.json", page: page, filters: %{}, conn: conn)
    end
  end

  @doc "One of the project's exports, to any member."
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, export} <- export(conn) do
      render(conn, "show.json", export: export, conn: conn)
    end
  end

  @doc """
  The export's zip, to any member, once it is `completed`. Before that it is
  503 `not_ready`. With cloud storage it redirects to a signed storage URL.
  """
  @spec download(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def download(conn, _params) do
    with {:ok, export} <- export(conn),
         :ok <- completed(export),
         {:ok, url} <- Lightning.Storage.ProjectFileDefinition.get_url(export) do
      case URI.parse(url) do
        %{scheme: "file", path: path} ->
          send_download(conn, {:file, path})

        _http_url ->
          redirect(conn, external: url)
      end
    end
  end

  defp export(conn) do
    with :ok <- Target.person(conn.assigns.scope) do
      Target.in_project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        {:project_users, :access_project},
        Request.param(conn, "id"),
        &Projects.get_project_file_for_project/2
      )
    end
  end

  defp project(conn, permission),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        permission
      )

  defp completed(%ProjectFile{status: :completed}), do: :ok
  defp completed(%ProjectFile{}), do: {:error, :not_ready}

  defp unsupported({:filter, filters}) do
    for key <- @unsupported_filters, Map.has_key?(filters, key) do
      Errors.entry(
        [:filter, key],
        {"can't be used to export history", code: :not_supported}
      )
    end
  end

  defp unsupported(_selection), do: []
end
