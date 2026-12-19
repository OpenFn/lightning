defmodule Lightning.Runs do
  @moduledoc """
  Gathers operations to create, update and delete Runs.
  """
  @behaviour Lightning.Extensions.RunQueue

  import Ecto.Query

  alias Ecto.Multi
  alias Lightning.Extensions.UsageLimiting.Context
  alias Lightning.Invocation.LogLine
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.Runs.Events
  alias Lightning.Runs.Handlers
  alias Lightning.Runs.PromExPlugin
  alias Lightning.Runs.Query
  alias Lightning.Runs.RunOptions
  alias Lightning.Scope
  alias Lightning.Services.RunQueue
  alias Lightning.Services.UsageLimiter
  alias Lightning.Workflows.Workflow
  alias Lightning.WorkOrders

  require Logger

  @doc """
  Enqueue a run to be processed.
  """
  @impl Lightning.Extensions.RunQueue
  def enqueue(run) do
    RunQueue.enqueue(run)
  end

  @impl Lightning.Extensions.RunQueue
  def enqueue_many(run) do
    RunQueue.enqueue_many(run)
  end

  # @doc """
  # Claim an available run.
  #
  # The `demand` parameter is used to request more than a since run,
  # all implementation should default to 1.
  # """
  @impl Lightning.Extensions.RunQueue
  def claim(demand, worker_name, queues) do
    RunQueue.claim(demand, worker_name, queues)
  end

  @doc """
  Get a run by id.

  Optionally preload associations by passing a list of atoms to `:include`.

      Lightning.Runs.get(id, include: [:workflow])
  """
  @spec get(Ecto.UUID.t(), [{:include, term()}]) ::
          Run.t() | nil
  def get(id, opts \\ []) do
    get_query(id, opts)
    |> Repo.one()
  end

  @doc """
  Get a run by id, scoped to a specific project.

  Joins through `work_order -> workflow` to verify the run belongs to the
  given project. Returns `{:error, :not_found}` if the id is malformed, or the
  run doesn't exist or belongs to a different project.

  Accepts an `:include` option to preload associations, e.g.
  `get_for_project(project_id, id, include: [:steps])`.
  """
  @spec get_for_project(Ecto.UUID.t(), term(), keyword()) ::
          {:ok, Run.t()} | {:error, :not_found}
  def get_for_project(project_id, id, opts \\ []) do
    if Lightning.Validators.valid_uuid?(id) do
      from(r in Run,
        join: wo in assoc(r, :work_order),
        join: w in assoc(wo, :workflow),
        where: r.id == ^id and w.project_id == ^project_id,
        preload: ^Keyword.get(opts, :include, [])
      )
      |> Repo.fetch_one()
    else
      {:error, :not_found}
    end
  end

  @doc """
  The id of the project the run `id` sits in, or `{:error, :not_found}` when
  no run has that id.
  """
  @spec get_project_id(Ecto.UUID.t()) ::
          {:ok, Ecto.UUID.t()} | {:error, :not_found}
  def get_project_id(id) do
    from(r in Run,
      join: wo in assoc(r, :work_order),
      join: w in assoc(wo, :workflow),
      where: r.id == ^id,
      select: w.project_id
    )
    |> Repo.fetch_one()
  end

  @doc """
  Get a run by id, preloading the snapshot and its credential.
  """
  @spec get_for_worker(Ecto.UUID.t()) :: Run.t() | nil
  def get_for_worker(id) do
    Multi.new()
    |> Multi.one(
      :__pre_check_run__,
      get_query(id, include: [snapshot: [:workflow, jobs: :credential]])
    )
    |> Multi.merge(fn %{__pre_check_run__: run} ->
      Multi.new() |> Multi.put(:run, run)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{run: run}} -> run
    end
  end

  defp get_query(id, opts) do
    preloads = opts |> Keyword.get(:include, [])

    from(r in Run, where: r.id == ^id, preload: ^preloads)
  end

  @spec get_run_options(
          workflow_id :: Ecto.UUID.t(),
          project_id :: Ecto.UUID.t()
        ) :: RunOptions.t()
  def get_run_options(workflow_id, project_id) do
    workflow_options =
      Workflow
      |> where(id: ^workflow_id)
      |> select([w], map(w, [:enable_job_logs]))
      |> Repo.one!()

    project_options =
      UsageLimiter.get_run_options(%Context{project_id: project_id})

    struct(RunOptions, Enum.into(project_options, workflow_options))
  end

  @doc """
  Returns only the dataclip body as a string
  """
  def get_dataclip_body(%Run{} = run) do
    from(d in Ecto.assoc(run, :dataclip),
      select: type(d.body, :string)
    )
    |> Repo.one()
  end

  @doc """
  Returns only the dataclip request as a string
  """
  def get_dataclip_request(%Run{} = run) do
    from(d in Ecto.assoc(run, :dataclip),
      select: type(d.request, :string)
    )
    |> Repo.one()
  end

  @doc """
  Returns a run's dataclip formatted for use as state.

  Only `http_request` and stored kafka dataclips are changed,
  their `body` is nested inside a `"data"` key and `request` data
  is added as a `"request"` key.

  See LightingWeb.RunChannel.handle_in("fetch:dataclip", _, _)
  for more details.
  """
  @spec get_input(Run.t()) :: String.t() | nil
  def get_input(%Run{} = run) do
    from(d in Ecto.assoc(run, :dataclip),
      select:
        type(
          fragment(
            """
            CASE WHEN type IN ('http_request', 'kafka')
            THEN jsonb_build_object('data', ?, 'request', ?)
            ELSE ? END
            """,
            d.body,
            d.request,
            d.body
          ),
          :string
        )
    )
    |> Repo.one()
  end

  @doc """
  Clears the body and request fields of the dataclip associated with the given run.
  """
  @spec wipe_dataclips(Run.t()) :: :ok
  def wipe_dataclips(%Run{} = run) do
    run
    |> Ecto.assoc(:dataclip)
    |> select([d], d)
    |> Lightning.Invocation.Query.wipe_dataclips()
    |> Repo.update_all([])
    |> then(fn
      {1, [dataclip]} ->
        Events.dataclip_updated(run.id, dataclip)
        :ok

      {0, []} ->
        :ok
    end)
  end

  @spec get_credential(Run.t(), Ecto.UUID.t()) ::
          Lightning.Credentials.Credential.t() | nil
  def get_credential(%Run{} = run, id) do
    from(c in Ecto.assoc(run, [:workflow, :jobs, :credential]),
      where: c.id == ^id
    )
    |> Repo.one()
  end

  def start_run(%Run{} = run, params \\ %{}) do
    Handlers.StartRun.call(run, params)
  end

  @spec complete_run(Run.t(), %{optional(any()) => any()}) ::
          {:ok, Run.t()} | {:error, Ecto.Changeset.t(Run.t())}
  def complete_run(run, params) do
    params = wrap_final_state(params)
    Handlers.CompleteRun.call(run, params)
  end

  defp wrap_final_state(%{"final_state" => state} = params)
       when not is_map(state) and not is_nil(state) do
    Map.put(params, "final_state", %{"value" => state})
  end

  defp wrap_final_state(params), do: params

  @spec update_run(Ecto.Changeset.t(Run.t())) ::
          {:ok, Run.t()} | {:error, Ecto.Changeset.t(Run.t())}
  def update_run(%Ecto.Changeset{data: %Run{}} = changeset) do
    run_id = Ecto.Changeset.get_field(changeset, :id)

    run_query =
      from(a in Run,
        where: a.id == ^run_id,
        lock: "FOR UPDATE"
      )

    update_query =
      Run
      |> with_cte("subset", as: ^run_query)
      |> join(:inner, [a], s in fragment(~s("subset")), on: a.id == s.id)
      |> select([a, _], a)

    case update_runs(update_query, changeset) do
      {:ok, %{runs: {1, [run]}}} ->
        {:ok, run}

      {:error, _op, changeset, _changes} ->
        {:error, changeset}
    end
  end

  def update_runs(update_query, updates) do
    updates =
      case updates do
        %Ecto.Changeset{changes: changes} -> [set: changes |> Enum.into([])]
        updates when is_list(updates) -> updates
      end

    Ecto.Multi.new()
    |> Ecto.Multi.update_all(:runs, update_query, updates)
    |> Ecto.Multi.run(:post, fn _repo, %{runs: {_, runs}} ->
      Enum.each(runs, fn run ->
        {:ok, _run} = Lightning.WorkOrders.update_state(run)
      end)

      {:ok, nil}
    end)
    |> Repo.transaction()
    |> tap(fn result ->
      with {:ok, %{runs: {_n, runs}}} <- result do
        # TODO: remove the requirement for events to be hydrated with a specific
        # set of preloads.
        runs
        |> Enum.map(fn run ->
          Repo.preload(run, [
            :snapshot,
            :created_by,
            :starting_trigger,
            workflow: [:project]
          ])
        end)
        |> Enum.each(fn run ->
          # Broadcast to run-specific topic (for run viewer)
          Events.run_updated(run)
          # Broadcast to project topic (for workflow channel/history)
          Lightning.WorkOrders.Events.run_updated(run.workflow.project_id, run)
        end)
      end
    end)
  end

  def append_run_log(run, params, scrubber \\ nil) do
    LogLine.new(run, params, scrubber)
    |> Ecto.Changeset.validate_change(:step_id, fn _field, step_id ->
      if is_nil(step_id) do
        []
      else
        where(Lightning.RunStep, step_id: ^step_id, run_id: ^run.id)
        |> Repo.exists?()
        |> if do
          []
        else
          [{:step_id, {"must be associated with the run", code: :not_found}}]
        end
      end
    end)
    |> Repo.insert()
    |> case do
      {:ok, log_line} ->
        Events.log_appended(log_line)
        {:ok, log_line}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Appends multiple log lines to a run in a batch operation.

  Returns `{:ok, [%LogLine{}, ...]}` if all logs are inserted successfully, or `{:error, changeset}`
  for the first validation error encountered.
  """
  def append_run_logs_batch(run, log_entries, scrubber \\ nil)
      when is_list(log_entries) do
    valid_step_ids = fetch_valid_step_ids(run, log_entries)

    changesets =
      Enum.map(log_entries, fn log_entry ->
        LogLine.new(run, log_entry, scrubber)
        |> Ecto.Changeset.validate_change(:step_id, fn _field, step_id ->
          validate_step_id(step_id, valid_step_ids)
        end)
      end)

    with {:ok, log_lines} <- insert_all_logs(changesets) do
      Enum.each(log_lines, &Events.log_appended/1)

      {:ok, log_lines}
    end
  end

  defp fetch_valid_step_ids(run, log_entries) do
    step_ids =
      log_entries
      |> Enum.map(&(Map.get(&1, "step_id") || Map.get(&1, :step_id)))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if Enum.empty?(step_ids) do
      []
    else
      from(s in Lightning.RunStep,
        where: s.step_id in ^step_ids and s.run_id == ^run.id,
        select: s.step_id
      )
      |> Repo.all()
    end
  end

  defp validate_step_id(nil, _valid_step_ids), do: []

  defp validate_step_id(step_id, valid_step_ids) do
    if step_id in valid_step_ids do
      []
    else
      [{:step_id, {"must be associated with the run", code: :not_found}}]
    end
  end

  defp insert_all_logs(changesets) do
    case Enum.find(changesets, fn cs -> not cs.valid? end) do
      nil ->
        entries =
          Enum.map(changesets, fn changeset ->
            changeset
            |> Ecto.Changeset.apply_changes()
            |> Map.take(LogLine.__schema__(:fields))
          end)

        {_count, log_lines} =
          Repo.insert_all(
            Lightning.Invocation.LogLine,
            entries,
            returning: true
          )

        {:ok, log_lines}

      invalid_changeset ->
        {:error, invalid_changeset}
    end
  end

  @doc """
  Creates a Step for a given run and job.

  The Step is created and marked as started at the current time.
  """
  @spec start_step(Run.t(), map()) ::
          {:ok, Lightning.Invocation.Step.t()} | {:error, Ecto.Changeset.t()}
  def start_step(run, params) do
    Handlers.StartStep.call(run, params)
  end

  @spec complete_step(map(), Lightning.Runs.RunOptions) ::
          {:ok, Lightning.Invocation.Step.t()} | {:error, Ecto.Changeset.t()}
  def complete_step(params, options \\ Lightning.Runs.RunOptions) do
    Handlers.CompleteStep.call(params, options)
  end

  @max_claim_requeues 3
  @requeue_batch_size 100

  @doc false
  def max_claim_requeues, do: @max_claim_requeues

  @doc false
  def requeue_batch_size, do: @requeue_batch_size

  @doc """
  Checks that a worker token still belongs to the run's current claim and, if
  that claim is waiting for its first join, clears `claim_expires_at` so the
  run cannot be requeued out from under the worker.

  Tokens minted without a `claimed_at` claim (from an older release during a
  rolling deploy, or tests minting bare tokens) are accepted as long as the
  run has no active claim lease.
  """
  @spec acknowledge_claim(Run.t(), map()) ::
          {:ok, Run.t()} | {:error, :stale_claim}
  def acknowledge_claim(%Run{} = run, claims) do
    case Map.fetch(claims, "claimed_at") do
      {:ok, claimed_at_us} ->
        with {:ok, token_claimed_at} <- decode_claimed_at(claimed_at_us),
             true <- same_instant?(run.claimed_at, token_claimed_at) do
          clear_claim_lease(run, token_claimed_at)
        else
          _ -> {:error, :stale_claim}
        end

      :error ->
        if is_nil(run.claim_expires_at),
          do: {:ok, run},
          else: {:error, :stale_claim}
    end
  end

  defp decode_claimed_at(claimed_at_us) when is_integer(claimed_at_us) do
    DateTime.from_unix(claimed_at_us, :microsecond)
  end

  defp decode_claimed_at(_), do: {:error, :invalid}

  defp same_instant?(%DateTime{} = a, %DateTime{} = b),
    do: DateTime.compare(a, b) == :eq

  defp same_instant?(_, _), do: false

  defp clear_claim_lease(%Run{claim_expires_at: nil} = run, _claimed_at),
    do: {:ok, run}

  defp clear_claim_lease(%Run{id: id} = run, claimed_at) do
    query =
      from(r in Run,
        where: r.id == ^id,
        where: r.claimed_at == ^claimed_at,
        where: r.state in [:claimed, :started]
      )

    case Repo.update_all(query, set: [claim_expires_at: nil]) do
      {1, _} -> {:ok, %{run | claim_expires_at: nil}}
      {0, _} -> {:error, :stale_claim}
    end
  end

  @doc """
  Puts up to `limit` claimed runs whose claim expired before any worker joined
  back on the queue, up to `max_requeues` times per run.

  Runs whose input dataclip has already been wiped are left alone so they are
  never re-run with missing input; `Lightning.Janitor` marks them lost once
  their run timeout passes.
  """
  @spec requeue_expired_claims(non_neg_integer(), pos_integer()) ::
          {:ok, [Run.t()]} | {:error, any()}
  def requeue_expired_claims(
        max_requeues \\ @max_claim_requeues,
        limit \\ @requeue_batch_size
      ) do
    subset_query =
      Query.expired_claims(max_requeues, limit)
      |> select([r], %{id: r.id})

    update_query =
      Run
      |> with_cte("expired_claims", as: ^subset_query)
      |> join(:inner, [r], s in fragment(~s("expired_claims")), on: r.id == s.id)
      |> select([r, _], r)

    case update_runs(update_query,
           set: [
             state: :available,
             claimed_at: nil,
             claim_expires_at: nil,
             worker_name: nil,
             updated_at: DateTime.utc_now()
           ],
           inc: [requeue_count: 1]
         ) do
      {:ok, %{runs: {_count, runs}}} ->
        Enum.each(runs, fn run ->
          PromExPlugin.fire_requeued_run_event()
          WorkOrders.Events.run_requeued(run)

          Logger.warning(fn ->
            "Requeued run #{run.id} after expired claim " <>
              "(attempt #{run.requeue_count}/#{max_requeues})"
          end)
        end)

        {:ok, runs}

      {:error, _op, reason, _changes} ->
        {:error, reason}
    end
  end

  @spec mark_run_lost(Lightning.Run.t()) ::
          {:ok, any()} | {:error, any()}
  def mark_run_lost(%Run{} = run) do
    error_type =
      case run.state do
        :claimed -> "LostAfterClaim"
        :started -> "LostAfterStart"
        _other -> "UnknownReason"
      end

    result =
      Repo.transaction(fn ->
        case complete_run(run, %{state: "lost", error_type: error_type}) do
          {:ok, updated_run} ->
            Ecto.assoc(run, :steps)
            |> where([r], is_nil(r.exit_reason))
            |> mark_steps_lost()

            {:ok, updated_run}

          {:error, changeset} ->
            Repo.rollback({:error, :already_completed, changeset})
        end
      end)

    case result do
      {:ok, {:ok, updated_run}} ->
        PromExPlugin.fire_lost_run_event()

        Logger.warning(fn ->
          "Detected lost run with reason #{error_type}: #{inspect(run)}"
        end)

        {:ok, updated_run}

      {:error, {:error, :already_completed, _changeset}} ->
        {:error, :already_completed}

      error ->
        error
    end
  end

  @doc """
  Cancels an available run, transitioning it to `:cancelled` state.

  The run must be in `:available` state. The state guard is enforced
  atomically in the UPDATE query (not just in-memory), so a concurrent
  claim by a worker cannot be overwritten.

  Returns `{:error, :not_available}` if the run is not in `:available` state.
  """
  @spec cancel_run(Run.t()) ::
          {:ok, Run.t()} | {:error, :not_available | Ecto.Changeset.t()}
  def cancel_run(%Run{} = run) do
    subset_query =
      from(r in Run,
        where: r.id == ^run.id,
        where: r.state == :available,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    update_query =
      Run
      |> with_cte("cancel_subset", as: ^subset_query)
      |> join(:inner, [r], s in fragment(~s("cancel_subset")), on: r.id == s.id)
      |> select([r, _], r)

    case update_runs(update_query,
           set: [state: :cancelled, updated_at: DateTime.utc_now()]
         ) do
      {:ok, %{runs: {1, [cancelled_run]}}} ->
        {:ok, cancelled_run}

      {:ok, %{runs: {0, []}}} ->
        {:error, :not_available}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Atomically cancels up to `limit` available runs belonging to the given
  work order IDs, scoped to the given project. Returns the result of
  `update_runs/2` which handles work order state updates and event
  broadcasting.
  """
  @spec cancel_available_for_work_orders(
          [Ecto.UUID.t()],
          Ecto.UUID.t(),
          pos_integer()
        ) ::
          {:ok, map()} | {:error, any()}
  def cancel_available_for_work_orders(work_order_ids, project_id, limit \\ 100) do
    subset_query =
      from(r in Run,
        join: wo in assoc(r, :work_order),
        join: w in assoc(wo, :workflow),
        where: r.work_order_id in ^work_order_ids,
        where: w.project_id == ^project_id,
        where: r.state == :available,
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    update_query =
      Run
      |> with_cte("cancel_subset", as: ^subset_query)
      |> join(:inner, [r], s in fragment(~s("cancel_subset")), on: r.id == s.id)
      |> select([r, _], r)

    update_runs(update_query,
      set: [state: :cancelled, updated_at: DateTime.utc_now()]
    )
  end

  @spec mark_steps_lost(Ecto.Queryable.t()) :: {:ok, non_neg_integer()}
  def mark_steps_lost(steps_query) do
    {updated_count, nil} =
      Repo.update_all(
        steps_query,
        [set: [exit_reason: "lost", finished_at: DateTime.utc_now()]],
        returning: false
      )

    {:ok, updated_count}
  end

  @doc "Subscribes to the events of a single run."
  defdelegate subscribe(run), to: Events

  @doc """
  A page of the runs of `project`, or of every project the caller may list,
  narrowed by `filters` (see `Lightning.Invocation.Query.filter_runs/2`).
  """
  @spec paginate_runs_for(Project.t() | Scope.t(), map(), keyword()) ::
          Scrivener.Page.t()
  def paginate_runs_for(project_or_scope, filters, page) do
    project_or_scope
    |> Lightning.Invocation.Query.runs_for()
    |> Lightning.Invocation.Query.filter_runs(filters)
    |> Repo.paginate(page)
  end

  @spec get_project_id_for_run(Run.t()) :: Ecto.UUID.t() | nil
  def get_project_id_for_run(run) do
    Ecto.assoc(run, [:work_order, :workflow, :project])
    |> select([p], p.id)
    |> Repo.one()
  end

  def get_log_lines(run, order \\ :asc) do
    Ecto.assoc(run, :log_lines)
    |> order_by([{^order, :timestamp}])
    |> Repo.stream()
  end
end
