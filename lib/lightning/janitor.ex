defmodule Lightning.Janitor do
  @moduledoc """
  The Janitor is responsible for detecting runs that have been "lost" due to
  communication issues with the worker.

  Every X minutes the Janitor will check to ensure that no runs have been
  running for more than Y seconds.

  Configure your maximum run runtime with a WORKER_MAX_RUN_DURATION_SECONDS environment
  variable; the grace period will be an additional 20%.
  """

  use Oban.Worker,
    queue: :background,
    priority: 1,
    max_attempts: 10,
    unique: [period: 55]

  alias Lightning.Repo
  alias Lightning.Runs

  require Logger

  @doc """
  The perform function takes an `%Oban.Job`, allowing this module to be invoked
  by the Oban cron plugin.
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: find_and_update_lost()

  @max_requeue_batches 10

  @doc """
  The find_and_update_lost function determines the current time, finds all
  runs that were claimed before the earliest allowable claim time for
  unfinished runs, and marks them as lost.
  """
  def find_and_update_lost do
    # Requeue expired, unjoined claims before sweeping lost runs so a run
    # whose run_timeout_ms is shorter than the janitor interval is retried
    # rather than marked lost. If requeuing fails, abort and let Oban retry.
    # If the batch cap is reached, yield the single :background slot and still
    # sweep truly lost runs — `Runs.Query.lost/0` excludes recoverable leased
    # claims, so remaining expired ones wait for the next tick.
    case requeue_all_expired_claims(@max_requeue_batches) do
      :ok ->
        sweep_lost_runs()

      :partial ->
        Logger.warning(
          "Janitor: reached requeue batch cap (#{@max_requeue_batches}); " <>
            "remaining expired claims will be retried on the next run"
        )

        sweep_lost_runs()

      {:error, reason} = error ->
        Logger.error(
          "Janitor Unexpected: could not requeue expired claims " <>
            "for #{inspect(reason)}"
        )

        error
    end
  end

  defp requeue_all_expired_claims(0), do: :partial

  defp requeue_all_expired_claims(batches_left) do
    batch_size = Runs.requeue_batch_size()

    case Runs.requeue_expired_claims(Runs.max_claim_requeues(), batch_size) do
      {:ok, runs} when length(runs) < batch_size -> :ok
      {:ok, _runs} -> requeue_all_expired_claims(batches_left - 1)
      {:error, _reason} = error -> error
    end
  end

  defp sweep_lost_runs do
    stream =
      Runs.Query.lost()
      |> Repo.stream()

    Repo.transaction(fn ->
      stream
      |> Stream.each(fn run ->
        case Runs.mark_run_lost(run) do
          {:ok, _updated_run} ->
            run
            |> Repo.preload(work_order: [:workflow])
            |> Lightning.FailureAlerter.alert_on_failure()

          {:error, :already_completed} ->
            Logger.error(
              "Janitor Unexpected: Run #{run.id} already completed despite row lock"
            )

            :ok

          {:error, reason} ->
            Logger.error(
              "Janitor Unexpected: Run #{run.id} could not be marked as lost for #{inspect(reason)}"
            )

            :ok
        end
      end)
      |> Stream.run()

      # Note that this is a safety net which marks individual steps in a finished
      # run as lost if we have no data on them.
      Runs.Query.lost_steps() |> Runs.mark_steps_lost()
    end)
  end
end
