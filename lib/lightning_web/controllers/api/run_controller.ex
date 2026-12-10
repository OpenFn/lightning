defmodule LightningWeb.API.RunController do
  @moduledoc """
  API controller for managing runs.

  ## Query Parameters

  - `page` - Page number (default: 1)
  - `page_size` - Number of items per page (default: 10, at most 100)
  - `state` - Filter by state (comma-separated). Valid values: available, claimed, started, success, failed, crashed, cancelled, killed, exception, lost
  - `inserted_after` - Filter runs created after this ISO8601 datetime
  - `inserted_before` - Filter runs created before this ISO8601 datetime
  - `updated_after` - Filter runs updated after this ISO8601 datetime
  - `updated_before` - Filter runs updated before this ISO8601 datetime
  - `project_id` - The project the runs come from

  The service account must send `project_id` on the list, as these tables grow
  with every run; leaving it out is 400 `invalid_parameter`.

  ## Examples

      GET /api/runs?page=1&page_size=20
      GET /api/runs?inserted_after=2024-01-01T00:00:00Z
      GET /api/runs?inserted_after=2024-01-01T00:00:00Z&inserted_before=2024-12-31T23:59:59Z
      GET /api/projects/:project_id/runs?inserted_after=2024-01-01T00:00:00Z

  ## Sample curl requests

  List all runs:

  ```bash
  curl http://localhost:4000/api/runs \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Get a single run:

  ```bash
  curl http://localhost:4000/api/runs/$RUN_ID \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Filter by project, workflow, work order, or date range:

  ```bash
  curl "http://localhost:4000/api/runs?project_id=$PID&inserted_after=2024-01-01T00:00:00Z" \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Nested route — runs for a specific project:

  ```bash
  curl http://localhost:4000/api/projects/$PROJECT_ID/runs \\
    -H "Authorization: Bearer $TOKEN"
  ```

  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Runs
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.RunJSON

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show, :steps]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :run_workflow}
       when action in [:update, :retry]

  @doc """
  Lists the runs of the projects the caller may access, or of one project on the
  nested route, narrowed by the query's filters.

  The caller is authorised before the query is read, so a caller who may not see
  the project learns nothing from its filters. Every bad filter is reported in
  one 400 `invalid_parameter`.

  ## Examples

      GET /api/runs?page=2&page_size=50&state=failed,crashed
      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d/runs?inserted_after=2024-01-01T00:00:00Z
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
           |> Filters.runs(conn.assigns.scope)
           |> Errors.refuse_parameters() do
      list(project, conn, params, filters)
    end
  end

  def index(conn, params) do
    with {:ok, filters} <-
           params
           |> Filters.runs(conn.assigns.scope)
           |> Errors.refuse_parameters() do
      list(conn.assigns.scope, conn, params, filters)
    end
  end

  @doc """
  Shows a run to a caller who may access its project.

  On `/api/runs/:id`, `LightningWeb.API.Target.in_project_of/5` decides who
  learns that an id names no run. On the nested route the path's project is
  checked first, and a run outside it is 404 `not_found`.

  ## Examples

      GET /api/runs/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-.../runs/a1b2c3d4-...
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(%{path_params: %{"project_id" => _}} = conn, _params) do
    with {:ok, run} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &Runs.get_for_project(&1, &2, include: [work_order: :workflow])
           ) do
      render(conn, "show.json", run: run, conn: conn)
    end
  end

  def show(conn, _params) do
    with {:ok, run} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :access_project},
             &Runs.get_project_id/1,
             &Runs.get_for_project(&1, &2, include: [work_order: :workflow])
           ) do
      render(conn, "show.json", run: run, conn: conn)
    end
  end

  @doc """
  Lists a run's steps in the order they ran, optionally one job's
  (`job_id`). v3 only. Not paged.

      GET /api/v3/runs/:id/steps?job_id=...
  """
  @spec steps(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def steps(conn, params) do
    with {:ok, run} <- find_run(conn, {:project_users, :access_project}),
         {:ok, job_id} <- job_id_filter(params) do
      render(conn, "steps.json",
        steps: Runs.list_steps(run, job_id: job_id),
        conn: conn
      )
    end
  end

  @doc """
  Cancels a run no worker has claimed yet. The body sets `state` to
  `cancelled`, the only change accepted. v3 only.

      PATCH /api/v3/runs/:id
      {"data": {"type": "runs", "id": "...", "attributes": {"state": "cancelled"}}}
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with :ok <- person_only(conn.assigns.scope),
         {:ok, run} <- find_run(conn, {:project_users, :run_workflow}),
         {:ok, body} <-
           Request.document(conn, "runs", attributes: [:state], id: run.id),
         :ok <- Errors.refuse(body.entries ++ state_entries(body.attributes)),
         {:ok, cancelled} <- cancel(run) do
      render(conn, "show.json", run: cancelled, conn: conn)
    end
  end

  @doc """
  Retries a run from one of its steps: a new run on the same work order,
  starting from that step with the step's original input. v3 only.

      POST /api/v3/runs/:id/retries
      {"data": {"type": "runs", "attributes": {"step_id": "..."}}}
  """
  @spec retry(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def retry(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person_only(scope),
         {:ok, run} <-
           find_run(conn, {:project_users, :run_workflow},
             work_order: [workflow: :project]
           ),
         :ok <- workflow_live(run),
         {:ok, body} <- Request.document(conn, "runs", attributes: [:step_id]),
         :ok <- Errors.refuse(body.entries),
         {:ok, step} <- retry_step(run, body.attributes),
         :ok <- WorkOrders.limit_run_creation(run.work_order.workflow.project_id),
         {:ok, new_run} <-
           WorkOrders.retry(run.id, step.id, created_by: scope.actor) do
      conn
      |> put_status(:created)
      |> render("show.json", run: new_run, conn: conn)
    end
  end

  # Running and retrying record the user who started the run, so only a
  # person may; the service account has no user to record.
  defp person_only(%{actor: %User{}}), do: :ok
  defp person_only(_scope), do: {:error, :forbidden}

  defp find_run(conn, permission, include \\ []) do
    get = &Runs.get_for_project(&1, &2, include: include)

    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Runs.get_project_id/1,
      get
    )
  end

  defp job_id_filter(%{"job_id" => job_id}) do
    case Ecto.UUID.cast(job_id) do
      {:ok, id} ->
        {:ok, id}

      :error ->
        {:error,
         LightningWeb.API.Problem.new(:invalid_parameter,
           errors: [
             Errors.entry(
               {:parameter, "job_id"},
               {"is not a UUID", code: :type}
             )
           ]
         )}
    end
  end

  defp job_id_filter(_params), do: {:ok, nil}

  @state_pointer [:data, :attributes, :state]

  defp state_entries(%{"state" => "cancelled"}), do: []

  defp state_entries(%{"state" => _other}),
    do: [
      Errors.entry(@state_pointer, {~s(must be "cancelled"), code: :not_allowed})
    ]

  defp state_entries(_attributes),
    do: [Errors.entry(@state_pointer, {"can't be blank", code: :required})]

  defp cancel(run) do
    case Runs.cancel_run(run) do
      {:ok, run} ->
        {:ok, run}

      {:error, :not_available} ->
        Errors.refuse([
          Errors.entry(
            @state_pointer,
            {"only a run no worker has claimed can be cancelled",
             code: :not_allowed}
          )
        ])

      {:error, _reason} = error ->
        error
    end
  end

  defp workflow_live(%{work_order: %{workflow: %{deleted_at: nil}}}), do: :ok
  defp workflow_live(_run), do: {:error, :scheduled_for_deletion}

  @step_pointer [:data, :attributes, :step_id]

  defp retry_step(run, %{"step_id" => step_id}) when is_binary(step_id) do
    case Runs.get_step(run, step_id) do
      {:ok, step} ->
        if wiped?(run, step),
          do:
            Errors.refuse([
              Errors.entry(
                @step_pointer,
                {"the step's input has been erased", code: :dataclip_wiped}
              )
            ]),
          else: {:ok, step}

      {:error, :not_found} ->
        Errors.refuse([Errors.entry(@step_pointer, Errors.not_visible())])
    end
  end

  defp retry_step(_run, %{"step_id" => not_a_string})
       when not is_nil(not_a_string),
       do:
         Errors.refuse([
           Errors.entry(@step_pointer, {"is invalid", code: :type})
         ])

  defp retry_step(_run, _attributes),
    do:
      Errors.refuse([
        Errors.entry(@step_pointer, {"can't be blank", code: :required})
      ])

  # A project that keeps no inputs or outputs can never be retried, whether
  # or not the wipe has reached this step's input yet.
  defp wiped?(run, step) do
    run.work_order.workflow.project.retention_policy == :erase_all or
      is_nil(step.input_dataclip) or not is_nil(step.input_dataclip.wiped_at)
  end

  defp list(project_or_scope, conn, params, filters) do
    page =
      Runs.paginate_runs_for(project_or_scope, filters, Filters.page(params))

    render(conn, "index.json", page: page, filters: filters, conn: conn)
  end
end
