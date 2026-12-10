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

  alias Lightning.Policies.Permissions
  alias Lightning.Runs
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :run_workflow}
       when action in [:update, :retry]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:runs, :read_run_details}
       when action == :steps

  @not_a_uuid {"is not a UUID", validation: :cast, type: :binary_id}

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
  Cancels a run no worker has claimed yet. The body is `{"state": "cancelled"}`
  and nothing else.

      PATCH /api/runs/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, run} <- run_for(conn, :run_workflow, []),
         {:ok, entries} <- Request.check(conn, nil, [:state]),
         :ok <- Errors.refuse(entries ++ cancel_entries(conn.body_params)),
         {:ok, run} <- cancel(run) do
      render(conn, "show.json", run: run, conn: conn)
    end
  end

  defp cancel_entries(%{"state" => "cancelled"}), do: []

  defp cancel_entries(%{"state" => _other}),
    do: [
      Errors.entry(
        [:state],
        {"can only be cancelled", code: :not_allowed}
      )
    ]

  defp cancel_entries(_body),
    do: [Errors.entry([:state], {"can't be blank", validation: :required})]

  defp cancel(run) do
    case Runs.cancel_run(run) do
      {:ok, run} ->
        {:ok, run}

      {:error, :not_available} ->
        Errors.refuse([
          Errors.entry(
            [:state],
            {"a run a worker has claimed can't be cancelled", code: :not_allowed}
          )
        ])

      {:error, _changeset} = error ->
        error
    end
  end

  @doc """
  Retries a run from one of its steps, adding a new run to the same work
  order. The step's original input is reused.

      POST /api/runs/a1b2c3d4-.../retries
      {"step_id": "..."}
  """
  @spec retry(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def retry(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, run} <- run_for(conn, :run_workflow, [:steps]),
         {:ok, entries} <- Request.check(conn, nil, [:step_id]),
         {:ok, step_id} <- step_in(run, conn.body_params, entries),
         {:ok, project_id} <- Runs.get_project_id(run.id),
         :ok <- WorkOrders.limit_run_creation(project_id),
         {:ok, new_run} <- do_retry(run, step_id, scope.actor) do
      conn
      |> put_status(:created)
      |> render("created.json", run: new_run, conn: conn)
    end
  end

  defp step_in(run, body, entries) do
    step_entries =
      case Map.fetch(body, "step_id") do
        :error ->
          [Errors.entry([:step_id], {"can't be blank", validation: :required})]

        {:ok, id} ->
          case Ecto.UUID.cast(id) do
            {:ok, id} ->
              if Enum.any?(run.steps, &(&1.id == id)),
                do: [],
                else: [
                  Errors.entry(
                    [:step_id],
                    {"is not a step of this run", code: :not_found}
                  )
                ]

            :error ->
              [Errors.entry([:step_id], @not_a_uuid)]
          end
      end

    with :ok <- Errors.refuse(entries ++ step_entries),
         do: {:ok, String.downcase(body["step_id"])}
  end

  defp do_retry(run, step_id, actor) do
    case WorkOrders.retry(run.id, step_id, created_by: actor) do
      {:ok, run} ->
        {:ok, run}

      {:error, :workflow_deleted} ->
        {:error, :scheduled_for_deletion}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{input_dataclip_id: :step_id})}
    end
  end

  @doc """
  Lists a run's steps in the order they ran, optionally only those of one
  job.

      GET /api/runs/a1b2c3d4-.../steps?job_id=...
  """
  @spec steps(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def steps(conn, params) do
    with {:ok, run} <- run_for(conn, :read_run_details, [:steps]),
         {:ok, job_id} <- job_filter(params) do
      steps =
        run.steps
        |> Enum.filter(&(is_nil(job_id) or &1.job_id == job_id))
        |> Enum.sort_by(
          &{&1.started_at || &1.inserted_at, &1.inserted_at},
          fn a, b -> compare_times(a, b) != :gt end
        )

      render(conn, "steps.json", steps: steps, conn: conn)
    end
  end

  defp compare_times({a1, a2}, {b1, b2}) do
    case DateTime.compare(a1, b1) do
      :eq -> DateTime.compare(a2, b2)
      other -> other
    end
  end

  defp job_filter(%{"job_id" => job_id}) do
    case Ecto.UUID.cast(job_id) do
      {:ok, id} ->
        {:ok, id}

      :error ->
        {:error,
         Problem.new(:invalid_parameter,
           errors: [Errors.entry({:parameter, "job_id"}, @not_a_uuid)]
         )}
    end
  end

  defp job_filter(_params), do: {:ok, nil}

  # The run the path names, once the caller may apply `action` to its project.
  # The service account is refused first, on the part of the rule that needs
  # no run, so it hears 403 whether or not the run exists.
  defp run_for(conn, action, include) do
    scope = conn.assigns.scope

    with :ok <- Permissions.permit(:runs, action, scope, nil) do
      Target.in_project_of(
        scope,
        Request.param(conn, "id"),
        {:runs, action},
        &Runs.get_project_id/1,
        &Runs.get_for_project(&1, &2, include: include)
      )
    end
  end

  defp list(project_or_scope, conn, params, filters) do
    page =
      Runs.paginate_runs_for(project_or_scope, filters, Filters.page(params))

    render(conn, "index.json", page: page, filters: filters, conn: conn)
  end
end
