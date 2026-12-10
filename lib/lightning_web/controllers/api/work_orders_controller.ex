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

  alias Lightning.Accounts.User
  alias Lightning.Invocation
  alias Lightning.Workflows
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.WorkflowLive.Helpers, as: WorkflowHelpers

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.WorkOrderJSON

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :run_workflow}
       when action == :create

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
  Runs a workflow by hand, as the app's Run button does: a new work order and
  a run starting from `job_id`, or from the job `trigger_id` leads to, so
  earlier steps don't run. The input is `{}`, the object `body`, or the
  existing dataclip `dataclip_id`. v3 only.

      POST /api/v3/projects/:project_id/workflows/:workflow_id/work_orders
      {"data": {"type": "work_orders", "attributes": {"job_id": "...", "body": {}}}}

  The run uses the workflow as last saved: a client with unsaved changes saves
  them first, with `PATCH /api/projects/:project_id/workflows/:id`.
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person_only(scope),
         {:ok, workflow} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :run_workflow},
             Request.param(conn, "workflow_id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:jobs, :triggers, :edges, :project]
             )
           ),
         {:ok, body} <-
           Request.document(conn, "work_orders",
             attributes: [:job_id, :trigger_id, :dataclip_id, :body]
           ),
         :ok <- Errors.refuse(body.entries),
         {:ok, job, input} <- read_run_input(workflow, body.attributes),
         :ok <- WorkOrders.limit_run_creation(workflow.project_id),
         {:ok, %{workorder: work_order}} <-
           run(workflow, job, input, scope.actor) do
      [run | _] = work_order.runs

      conn
      |> put_status(:created)
      |> put_resp_header("x-meta-work-order-id", work_order.id)
      |> put_resp_header("x-meta-run-id", run.id)
      |> render("show.json", work_order: work_order, conn: conn)
    end
  end

  # A run records the user who started it, so only a person may start one.
  defp person_only(%{actor: %User{}}), do: :ok
  defp person_only(_scope), do: {:error, :forbidden}

  defp run(workflow, job, input, actor) do
    case WorkflowHelpers.run_workflow(workflow, input,
           project: workflow.project,
           selected_job: job,
           created_by: actor
         ) do
      {:ok, result} ->
        {:ok, result}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: [:data, :attributes])}

      {:error, :workflow_deleted} ->
        {:error, :not_found}

      {:error, %Lightning.Extensions.Message{} = message} ->
        {:error, :too_many_runs, message}
    end
  end

  @attributes [:data, :attributes]

  defp read_run_input(workflow, attributes) do
    {job, job_entries} = start_job(workflow, attributes)
    {input, input_entries} = input(workflow, attributes)

    with :ok <- Errors.refuse(job_entries ++ input_entries),
         do: {:ok, job, input}
  end

  defp start_job(workflow, attributes) do
    case {attributes["job_id"], attributes["trigger_id"]} do
      {nil, nil} ->
        {nil,
         [
           Errors.entry(
             @attributes ++ ["job_id"],
             {"send job_id or trigger_id", code: :required}
           )
         ]}

      {job_id, nil} ->
        case Enum.find(workflow.jobs, &(&1.id == job_id)) do
          nil ->
            {nil,
             [Errors.entry(@attributes ++ ["job_id"], Errors.not_visible())]}

          job ->
            {job, []}
        end

      {nil, trigger_id} ->
        trigger_job(workflow, trigger_id)

      {_job_id, _trigger_id} ->
        {nil,
         [
           Errors.entry(
             @attributes ++ ["trigger_id"],
             {"send job_id or trigger_id, not both", code: :exclusive}
           )
         ]}
    end
  end

  defp trigger_job(workflow, trigger_id) do
    pointer = @attributes ++ ["trigger_id"]

    with %{} <- Enum.find(workflow.triggers, &(&1.id == trigger_id)),
         %{target_job_id: job_id} <-
           Enum.find(workflow.edges, &(&1.source_trigger_id == trigger_id)),
         %{} = job <- Enum.find(workflow.jobs, &(&1.id == job_id)) do
      {job, []}
    else
      _missing -> {nil, [Errors.entry(pointer, Errors.not_visible())]}
    end
  end

  defp input(workflow, attributes) do
    case {Map.get(attributes, "dataclip_id"), Map.fetch(attributes, "body")} do
      {nil, :error} ->
        {%{"body" => "{}"}, []}

      {nil, {:ok, body}} when is_map(body) ->
        {%{"body" => Jason.encode!(body)}, []}

      {nil, {:ok, _body}} ->
        {nil,
         [
           Errors.entry(
             @attributes ++ ["body"],
             {"must be an object", code: :type}
           )
         ]}

      {dataclip_id, :error} ->
        existing_dataclip(workflow, dataclip_id)

      {_dataclip_id, {:ok, _body}} ->
        {nil,
         [
           Errors.entry(
             @attributes ++ ["body"],
             {"send dataclip_id or body, not both", code: :exclusive}
           )
         ]}
    end
  end

  defp existing_dataclip(workflow, dataclip_id) do
    pointer = @attributes ++ ["dataclip_id"]

    with {:ok, id} <- cast_id(dataclip_id),
         {:ok, dataclip} <-
           Invocation.get_dataclip_for_project(workflow.project_id, id) do
      if dataclip.wiped_at,
        do:
          {nil,
           [
             Errors.entry(
               pointer,
               {"the dataclip's body has been erased", code: :dataclip_wiped}
             )
           ]},
        else: {%{"dataclip_id" => dataclip.id}, []}
    else
      _missing -> {nil, [Errors.entry(pointer, Errors.not_visible())]}
    end
  end

  defp cast_id(id) when is_binary(id), do: Ecto.UUID.cast(id)
  defp cast_id(_id), do: :error
end
