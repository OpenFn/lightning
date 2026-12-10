defmodule LightningWeb.API.WorkOrdersController do
  @moduledoc """
  API controller for managing work orders.

  ## Query Parameters

  - `page` - Page number (default: 1)
  - `page_size` - Number of items per page (default: 10, at most 100)
  - `state` - Filter by state (comma-separated). Valid values: rejected, pending, running, success, failed, crashed, cancelled, killed, exception, lost
  - `inserted_after` - Filter work orders created after this ISO8601 datetime
  - `inserted_before` - Filter work orders created before this ISO8601 datetime
  - `updated_after` - Filter work orders updated after this ISO8601 datetime
  - `updated_before` - Filter work orders updated before this ISO8601 datetime
  - `project_id` - The project the work orders come from

  The service account must send `project_id` on the list, as these tables grow
  with every run; leaving it out is 400 `invalid_parameter`.

  ## Examples

      GET /api/work_orders?page=1&page_size=20
      GET /api/work_orders?inserted_after=2024-01-01T00:00:00Z
      GET /api/work_orders?inserted_after=2024-01-01T00:00:00Z&inserted_before=2024-12-31T23:59:59Z
      GET /api/projects/:project_id/work_orders?inserted_after=2024-01-01T00:00:00Z

  ## Sample curl requests

  List all work orders:

  ```bash
  curl http://localhost:4000/api/work_orders \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Get a single work order:

  ```bash
  curl http://localhost:4000/api/work_orders/$WORK_ORDER_ID \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Filter by comma-separated IDs:

  ```bash
  curl "http://localhost:4000/api/work_orders?id=$ID1,$ID2" \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Filter by project, workflow, or date range:

  ```bash
  curl "http://localhost:4000/api/work_orders?project_id=$PID&inserted_after=2024-01-01T00:00:00Z" \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Nested route — work orders for a specific project:

  ```bash
  curl http://localhost:4000/api/projects/$PROJECT_ID/work_orders \\
    -H "Authorization: Bearer $TOKEN"
  ```

  """
  use LightningWeb, :controller

  alias Lightning.Jobs
  alias Lightning.WorkOrders
  alias LightningWeb.API.BulkSelection
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :run_workflow}
       when action in [:retries, :cancellations]

  @doc """
  Lists the work orders of the projects the caller may access, or of one project
  on the nested route, narrowed by the query's filters.

  The caller is authorised before the query is read, so a caller who may not see
  the project learns nothing from its filters. Every bad filter is reported in
  one 400 `invalid_parameter`.

  ## Examples

      GET /api/work_orders?page=2&page_size=50&state=failed,crashed
      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d/work_orders?inserted_after=2024-01-01T00:00:00Z
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, %{"project_id" => _} = params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, filters} <-
           params
           |> Filters.work_orders(conn.assigns.scope)
           |> Errors.refuse_parameters() do
      list(project, conn, params, filters)
    end
  end

  def index(conn, params) do
    with {:ok, filters} <-
           params
           |> Filters.work_orders(conn.assigns.scope)
           |> Errors.refuse_parameters() do
      list(conn.assigns.scope, conn, params, filters)
    end
  end

  @doc """
  Shows a work order, with its runs, to a caller who may access its project.

  On `/api/work_orders/:id`, `LightningWeb.API.Target.in_project_of/5` decides
  who learns that an id names no work order. On the nested route the path's
  project is checked first, and a work order outside it is 404 `not_found`.

  ## Examples

      GET /api/work_orders/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-.../work_orders/a1b2c3d4-...
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(%{path_params: %{"project_id" => _}} = conn, _params) do
    with {:ok, work_order} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &WorkOrders.get_for_project(&1, &2, include: [:workflow, runs: []])
           ) do
      render(conn, "show.json", work_order: work_order, conn: conn)
    end
  end

  def show(conn, _params) do
    with {:ok, work_order} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :access_project},
             &WorkOrders.get_project_id/1,
             &WorkOrders.get_for_project(&1, &2, include: [:workflow, runs: []])
           ) do
      render(conn, "show.json", work_order: work_order, conn: conn)
    end
  end

  defp list(project_or_scope, conn, params, filters) do
    page =
      WorkOrders.paginate_work_orders_for(
        project_or_scope,
        filters,
        Filters.page(params)
      )

    render(conn, "index.json", page: page, filters: filters, conn: conn)
  end

  @doc """
  Retries many work orders of the path's project at once, those `filter`
  matches or those `work_order_ids` names, from each one's start or from the
  job `job_id`. Work orders whose input was wiped, or whose workflow was
  deleted, are skipped and counted as `discarded`.

  Only a person who may run workflows in the project (owner, admin, editor)
  may call it.

      POST /api/projects/:project_id/work_orders/retries
      {"filter": {"state": "failed"}, "job_id": "..."}
  """
  @spec retries(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def retries(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- Target.person(scope),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :run_workflow}
           ),
         {:ok, selection, entries} <-
           BulkSelection.read(conn, scope, [:filter, :work_order_ids, :job_id]),
         {job, job_entries} = read_job(conn.body_params, project),
         :ok <- Errors.refuse(entries ++ job_entries),
         work_orders = WorkOrders.list_for_bulk(project, selection),
         :ok <- check_workflow(work_orders, job),
         {:ok, counts} <-
           WorkOrders.retry_for_project(
             project,
             work_orders,
             job && job.id,
             scope.actor
           ) do
      conn
      |> put_status(:accepted)
      |> json(counts)
    end
  end

  @doc """
  Cancels the runs no worker has claimed yet of many work orders of the path's
  project, those `filter` matches or those `work_order_ids` names. Runs that
  have started are left alone. Answers how many runs were cancelled.

      POST /api/projects/:project_id/work_orders/cancellations
      {"work_order_ids": ["..."]}
  """
  @spec cancellations(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def cancellations(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- Target.person(scope),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :run_workflow}
           ),
         {:ok, selection, entries} <-
           BulkSelection.read(conn, scope, [:filter, :work_order_ids]),
         :ok <- Errors.refuse(entries),
         work_orders = WorkOrders.list_for_bulk(project, selection),
         {:ok, cancelled} <- WorkOrders.cancel_for_project(project, work_orders) do
      conn
      |> put_status(:accepted)
      |> json(%{cancelled: cancelled})
    end
  end

  defp read_job(%{"job_id" => nil}, _project), do: {nil, []}

  defp read_job(%{"job_id" => job_id}, project) do
    with {:ok, id} <- Request.id({[:job_id], job_id}),
         {:ok, job} <- Jobs.get_job_for_project(project.id, id) do
      {job, []}
    else
      {:error, {:invalid_id, _location}} ->
        {nil, [Errors.entry([:job_id], {"is not a UUID", code: :type})]}

      {:error, :not_found} ->
        {nil, [Errors.entry([:job_id], Errors.not_visible())]}
    end
  end

  defp read_job(_body, _project), do: {nil, []}

  defp check_workflow(_work_orders, nil), do: :ok

  defp check_workflow(work_orders, job) do
    if Enum.all?(work_orders, &(&1.workflow_id == job.workflow_id)),
      do: :ok,
      else:
        Errors.refuse([
          Errors.entry(
            [:job_id],
            {"every work order must be from the job's workflow", code: :mismatch}
          )
        ])
  end
end
