defmodule Lightning.Run do
  @moduledoc """
  Ecto model for Runs.


  """
  use Lightning.Schema

  import Lightning.ChangesetUtils
  import Lightning.Validators

  alias Lightning.Accounts.User
  alias Lightning.Invocation.LogLine
  alias Lightning.Invocation.Step
  alias Lightning.RunStep
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Snapshot
  alias Lightning.Workflows.Trigger
  alias Lightning.WorkOrder

  @valid_queues ~w(default fast_lane manual)

  @derive {Jason.Encoder,
           only: [
             :id,
             :work_order_id,
             :starting_job_id,
             :starting_trigger_id,
             :created_by_id,
             :state,
             :started_at,
             :finished_at,
             :priority,
             :queue,
             :error_type,
             :created_by,
             :starting_trigger,
             :steps,
             :work_order,
             :inserted_at,
             :final_dataclip_id
           ]}

  @active_states [:available, :claimed, :started]

  @final_states [
    :success,
    :failed,
    :crashed,
    :cancelled,
    :killed,
    :exception,
    :lost
  ]

  @states @active_states ++ @final_states

  @doc """
  Returns all possible states for a run.
  """
  def states, do: @states

  @doc """
  Returns the list of final states for a run.
  """
  def final_states, do: @final_states

  @doc """
  Returns the list of active (in-progress) states for a run.

  These are all non-final states: available, claimed, and started.
  """
  def active_states, do: @active_states

  # The worker's own vocabulary for a finished run. `Handlers.CompleteRun` reads
  # this inbound to turn a reason into a state; `Workflows.Stats` reads it back
  # out to name a run-level failure in an error signature. One table, so the two
  # directions cannot drift. `:lost` is Lightning's own word — a worker never
  # reports it, since a lost run is one that stopped reporting.
  @state_reasons %{
    success: "ok",
    failed: "fail",
    crashed: "crash",
    cancelled: "cancel",
    killed: "kill",
    exception: "exception",
    lost: "lost"
  }

  @doc """
  Returns the worker reason each final state came from, keyed by state.
  """
  def state_reasons, do: @state_reasons

  @states_by_reason Map.new(@state_reasons, fn {state, reason} ->
                      {reason, state}
                    end)

  @doc """
  Returns the final state each worker reason maps to, keyed by reason.

  The inverse of `state_reasons/0`, built from the same table so the two
  directions cannot drift.
  """
  def states_by_reason, do: @states_by_reason

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: Ecto.UUID.t() | nil,
          work_order: WorkOrder.t() | Ecto.Association.NotLoaded.t()
        }

  schema "runs" do
    belongs_to :work_order, WorkOrder

    # starting_job and starting_trigger have NO database-level FK constraint.
    # This is intentional: the snapshot system preserves the full job/trigger
    # data (name, body, adaptor, config) for every run, so the live rows in
    # the jobs/triggers tables can be freely deleted from workflows without
    # affecting audit history. These columns are bare UUID pointers used for
    # convenience lookups — the snapshot is the authoritative audit record.
    # See issue #4538 and migration 20260319103734 for context.
    belongs_to :starting_job, Job
    belongs_to :starting_trigger, Trigger
    belongs_to :created_by, User
    belongs_to :dataclip, Lightning.Invocation.Dataclip
    belongs_to :final_dataclip, Lightning.Invocation.Dataclip

    has_one :workflow, through: [:work_order, :workflow]
    belongs_to :snapshot, Snapshot

    has_many :log_lines, LogLine
    has_many :run_steps, RunStep

    many_to_many :steps, Step,
      join_through: RunStep,
      preload_order: [asc: :started_at]

    embeds_one :options, Lightning.Runs.RunOptions

    field :state, Ecto.Enum,
      values: @states,
      default: :available

    field :error_type, :string

    field :claimed_at, :utc_datetime_usec

    # Set by the claim, cleared when the claiming worker joins the run channel.
    # A claimed run still holding one after it passes never reached its worker,
    # and `Lightning.Runs.requeue_expired_claims/0` puts it back on the queue.
    # NULL on claims made before this existed, which keeps them out of that.
    field :claim_expires_at, :utc_datetime_usec
    field :requeue_count, :integer, default: 0

    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec

    field :priority, Ecto.Enum,
      values: [immediate: 0, normal: 1],
      default: :normal

    field :queue, :string, default: "default"

    field :worker_name, :string

    timestamps(type: :utc_datetime_usec)
  end

  def for(%Trigger{} = trigger, attrs) do
    %__MODULE__{}
    |> change()
    |> put_if_provided(:queue, attrs)
    |> put_assoc(:starting_trigger, trigger)
    |> put_assoc(:dataclip, attrs[:dataclip])
    |> put_assoc(:snapshot, attrs[:snapshot])
    |> put_embed(:options, attrs[:options])
    |> validate_required(:options)
    |> validate_required_assoc(:dataclip)
    |> validate_required_assoc(:snapshot)
    |> validate_required_assoc(:starting_trigger)
    |> validate_inclusion(:queue, @valid_queues)
  end

  def for(%Job{} = job, attrs) do
    %__MODULE__{priority: attrs[:priority]}
    |> change()
    |> put_if_provided(:queue, attrs)
    |> put_assoc(:created_by, attrs[:created_by])
    |> put_assoc(:dataclip, attrs[:dataclip])
    |> put_assoc(:snapshot, attrs[:snapshot])
    |> put_assoc(:starting_job, job)
    |> put_embed(:options, attrs[:options])
    |> validate_required(:options)
    |> validate_required_assoc(:created_by)
    |> validate_required_assoc(:dataclip)
    |> validate_required_assoc(:snapshot)
    |> validate_required_assoc(:starting_job)
    |> validate_inclusion(:queue, @valid_queues)
  end

  def new(attrs \\ %{}) do
    change(%__MODULE__{}, %{id: Ecto.UUID.generate()})
    |> change(attrs)
    |> validate()
  end

  @doc false
  def changeset(run, attrs) do
    run
    |> cast(attrs, [:work_order_id, :snapshot_id, :priority, :queue])
    |> cast_assoc(:steps, required: false)
    |> validate_required([:work_order_id, :snapshot_id])
    |> assoc_constraint(:work_order)
    |> validate()
  end

  def start(run, params) do
    run
    |> cast(params, [:started_at])
    |> put_change(:state, :started)
    |> validate_required([:started_at])
    |> validate_state_change()
  end

  @spec complete(%__MODULE__{}, %{optional(any()) => any()}) ::
          Ecto.Changeset.t()
  def complete(run, params) do
    run
    |> change()
    |> put_change(:state, nil)
    |> cast(params, [:state, :error_type, :finished_at, :final_dataclip_id])
    |> validate_required([:state, :finished_at])
    |> validate_inclusion(:state, @final_states)
    |> foreign_key_constraint(:final_dataclip_id)
    |> validate_state_change()
  end

  # credo:disable-for-next-line
  defp validate_state_change(changeset) do
    {changeset.data |> Map.get(:state), get_field(changeset, :state)}
    |> case do
      {:available, :claimed} ->
        changeset

      {:available, :cancelled} ->
        changeset

      {:available, to} ->
        changeset
        |> add_error(
          :state,
          "cannot mark run #{to} that has not been claimed by a worker",
          code: :not_allowed
        )

      {:claimed, :started} ->
        changeset |> validate_required([:started_at])

      {from, to} when from in @final_states and to in @final_states ->
        add_error(changeset, :state, "already in completed state",
          code: :not_allowed
        )

      {from, to} when from in [:claimed, :started] and to in @final_states ->
        changeset |> validate_required([:finished_at])

      {from, to} when from == to ->
        changeset

      {_from, _to} ->
        changeset
    end
  end

  defp validate(changeset) do
    changeset
    |> assoc_constraint(:work_order)
    |> assoc_constraint(:snapshot)
    |> check_constraint(:job, name: "validate_job_or_trigger")
    |> validate_inclusion(:queue, @valid_queues)
  end
end
