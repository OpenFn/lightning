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

  alias Lightning.Invocation
  alias Lightning.Workflows
  alias Lightning.WorkOrders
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
       {:runs, :run_workflow}
       when action == :create

  @not_a_uuid {"is not a UUID", validation: :cast, type: :binary_id}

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

  @doc """
  Runs a workflow by hand, as the editor's Run button does: from a job, or
  from the job a trigger leads to, with an empty input, a new `body`, or an
  existing dataclip. Answers 201 with the new work order, and its ids in the
  `x-meta-work-order-id` and `x-meta-run-id` headers.

  The run uses the workflow as last saved. A client with unsaved edits saves
  them first with `PATCH /api/projects/:project_id/workflows/:id`.

      POST /api/projects/:project_id/workflows/:workflow_id/work_orders
      {"job_id": "...", "body": {"patient": 42}}
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, workflow} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:runs, :run_workflow},
             Request.param(conn, "workflow_id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:jobs, :triggers, :edges, :project]
             )
           ),
         {:ok, entries} <-
           Request.check(conn, nil, [:job_id, :trigger_id, :dataclip_id, :body]),
         body = conn.body_params,
         {job, start_entries} = starting_job(workflow, body),
         input_entries = input_entries(workflow.project_id, body),
         :ok <- Errors.refuse(entries ++ start_entries ++ input_entries),
         :ok <- WorkOrders.limit_run_creation(workflow.project_id),
         {:ok, manual} <- manual(workflow, job, body, scope.actor),
         {:ok, work_order} <- WorkOrders.create_for(manual) do
      [run | _] = work_order.runs

      conn
      |> put_resp_header("x-meta-work-order-id", work_order.id)
      |> put_resp_header("x-meta-run-id", run.id)
      |> put_status(:created)
      |> render("created.json", work_order: work_order, conn: conn)
    end
  end

  defp starting_job(workflow, body) do
    case {Map.fetch(body, "job_id"), Map.fetch(body, "trigger_id")} do
      {:error, :error} ->
        {nil,
         [
           Errors.entry(
             [:job_id],
             {"send job_id or trigger_id", validation: :required}
           )
         ]}

      {{:ok, _}, {:ok, _}} ->
        {nil,
         [
           Errors.entry(
             [:trigger_id],
             {"send job_id or trigger_id, not both", code: :exclusive}
           )
         ]}

      {{:ok, job_id}, :error} ->
        with_uuid(:job_id, job_id, fn id ->
          Enum.find(workflow.jobs, &(&1.id == id))
        end)

      {:error, {:ok, trigger_id}} ->
        with_uuid(:trigger_id, trigger_id, fn id ->
          job_after_trigger(workflow, id)
        end)
    end
  end

  defp with_uuid(key, value, find) do
    with {:ok, id} <- Ecto.UUID.cast(value),
         %{} = job <- find.(id) do
      {job, []}
    else
      :error ->
        {nil, [Errors.entry([key], @not_a_uuid)]}

      nil ->
        {nil,
         [Errors.entry([key], {"is not in this workflow", code: :not_found})]}
    end
  end

  defp job_after_trigger(workflow, trigger_id) do
    with %{} <- Enum.find(workflow.triggers, &(&1.id == trigger_id)),
         %{target_job_id: job_id} <-
           Enum.find(workflow.edges, &(&1.source_trigger_id == trigger_id)) do
      Enum.find(workflow.jobs, &(&1.id == job_id))
    end
  end

  defp input_entries(_project_id, %{"dataclip_id" => _, "body" => _}),
    do: [
      Errors.entry(
        [:body],
        {"send dataclip_id or body, not both", code: :exclusive}
      )
    ]

  defp input_entries(project_id, %{"dataclip_id" => dataclip_id}) do
    with {:ok, id} <- Ecto.UUID.cast(dataclip_id),
         {:ok, dataclip} <- Invocation.get_dataclip_for_project(project_id, id) do
      if dataclip.wiped_at,
        do: [
          Errors.entry(
            [:dataclip_id],
            {"has been wiped", code: :dataclip_wiped}
          )
        ],
        else: []
    else
      :error ->
        [Errors.entry([:dataclip_id], @not_a_uuid)]

      {:error, :not_found} ->
        [Errors.entry([:dataclip_id], Errors.not_visible())]
    end
  end

  defp input_entries(_project_id, %{"body" => body}) when is_map(body), do: []

  defp input_entries(_project_id, %{"body" => _body}),
    do: [
      Errors.entry(
        [:body],
        {"is invalid", validation: :cast, type: :map}
      )
    ]

  defp input_entries(_project_id, _body), do: []

  defp manual(workflow, job, body, actor) do
    params =
      case body do
        %{"dataclip_id" => id} -> %{"dataclip_id" => id}
        %{"body" => input} -> %{"body" => Jason.encode!(input)}
        _empty -> %{"body" => "{}"}
      end

    params
    |> WorkOrders.Manual.new(
      project: workflow.project,
      workflow: workflow,
      job: job,
      created_by: actor
    )
    |> Ecto.Changeset.apply_action(:validate)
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
end
