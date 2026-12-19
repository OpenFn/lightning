defmodule Lightning.Workflows.Workflow do
  @moduledoc """
  Ecto model for Workflows.

  A Workflow contains the fields for defining a workflow.

  * `name`
    A plain text identifier. Any codepoint except a control character, see
    `Lightning.Validators.validate_name/3`, and at most 255 of them, which is
    the width of the column. The cap is higher than a job's 100 because
    workflow names predate any rule on the field, and nothing longer than the
    column width can already be stored.
  """
  use Lightning.Schema

  alias Lightning.Projects.Project
  alias Lightning.Validators
  alias Lightning.Workflows.Edge
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Snapshot
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowVersion

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: Ecto.UUID.t() | nil,
          name: String.t() | nil,
          project: nil | Project.t() | Ecto.Association.NotLoaded.t()
        }

  @json_fields [
    :id,
    :name,
    :project_id,
    :edges,
    :jobs,
    :triggers,
    :positions,
    :inserted_at,
    :updated_at,
    :concurrency,
    :enable_job_logs,
    :state
  ]

  @derive {Jason.Encoder, only: @json_fields}

  @doc """
  The fields this schema encodes to JSON.

  Exposed so a caller can render a subset without restating the list and letting
  the two drift apart. The REST API uses it to leave `:state` out, which names a
  lifecycle we have not shipped.
  """
  @spec json_fields() :: [atom()]
  def json_fields, do: @json_fields

  schema "workflows" do
    field :name, :string
    field :concurrency, :integer, default: nil
    field :enable_job_logs, :boolean, default: true
    field :positions, :map
    field :state, Ecto.Enum, values: [:draft, :live], default: :draft

    # the ordering of edges, triggers and jobs are intentional
    # ecto reverses the relations when inserting. so jobs->triggers->edges
    # triggers depend on jobs for cron_cursor_job_id
    has_many :edges, Edge, on_replace: :delete_if_exists
    has_many :triggers, Trigger, on_replace: :delete_if_exists
    has_many :jobs, Job, on_replace: :delete
    has_many :versions, WorkflowVersion, foreign_key: :workflow_id

    has_many :work_orders, Lightning.WorkOrder
    has_many :runs, through: [:work_orders, :runs]
    belongs_to :project, Project

    has_many :snapshots, Snapshot

    field :lock_version, :integer, default: 0
    field :deleted_at, :utc_datetime

    field :delete, :boolean, virtual: true

    timestamps()
  end

  @doc false
  def changeset(workflow, attrs) do
    workflow
    |> cast(attrs, [
      :name,
      :project_id,
      :concurrency,
      :enable_job_logs,
      :positions
    ])
    |> optimistic_lock(:lock_version)
    |> cast_assoc(:edges, with: &Edge.changeset/2)
    |> cast_assoc(:jobs, with: &Job.changeset/2)
    |> cast_assoc(:triggers, with: &Trigger.changeset/2)
    |> validate()
  end

  def validate(changeset) do
    changeset
    # First, so the length and presence checks below see the normalised value.
    # Here rather than in changeset/2 because the provisioning API builds its
    # own changeset and calls validate/1 directly.
    |> Validators.validate_name(
      :name,
      "workflow name can't contain control characters"
    )
    # positions is written straight into the workflow_snapshots.positions jsonb,
    # keys and all, and Postgres refuses a NUL anywhere inside jsonb.
    |> Validators.validate_no_null_bytes_deep(
      :positions,
      "positions can't contain a null byte"
    )
    |> Validators.validate_uuid(:project_id)
    |> Validators.validate_uuid(:id)
    |> assoc_constraint(:project)
    |> validate_number(:concurrency, greater_than_or_equal_to: 1)
    |> validate_required([:name])
    |> validate_length(:name,
      max: 255,
      message: "workflow name should be at most %{count} character(s)"
    )
    |> Validators.validate_name_fits_column(
      :name,
      "workflow name is too long, please use a shorter one"
    )
    |> unique_constraint(:id, name: "workflows_pkey")
    |> unique_constraint([:name, :project_id],
      message:
        "A workflow with this name already exists (possibly pending deletion) in this project."
    )
  end

  def request_deletion_changeset(workflow, attrs) do
    workflow
    |> cast(attrs, [:deleted_at])
  end

  @doc """
  Puts `state` in step with the triggers a changeset sends: `:live` when any
  of them is enabled, `:draft` when none is. A changeset that leaves the
  triggers alone keeps its state.
  """
  @spec sync_state(Ecto.Changeset.t(t())) :: Ecto.Changeset.t(t())
  def sync_state(%Ecto.Changeset{data: %__MODULE__{}} = changeset) do
    case fetch_change(changeset, :triggers) do
      {:ok, triggers} ->
        live? =
          triggers
          |> Enum.reject(&(&1.action in [:replace, :delete]))
          |> Enum.any?(&(get_field(&1, :enabled) == true))

        put_change(changeset, :state, if(live?, do: :live, else: :draft))

      :error ->
        changeset
    end
  end

  @doc """
  Returns true if the workflow has any triggers that are _going to be_ activated.

  New triggers are enabled by default, but existing triggers are only considered
  activated if their `enabled` field is _changed_ to `true`.
  """
  @spec workflow_activated?(Ecto.Changeset.t()) :: boolean()
  def workflow_activated?(%Ecto.Changeset{data: %Workflow{}} = changeset) do
    changeset
    |> get_assoc(:triggers)
    |> Enum.any?(fn trigger_changeset ->
      if trigger_changeset.data.__meta__.state == :built do
        get_field(trigger_changeset, :enabled) == true
      else
        get_change(trigger_changeset, :enabled) == true
      end
    end)
  end

  @doc """
  Forces an update to the workflows `updated_at` timestamp and the
  `lock_version`. This is useful when updating a child record like jobs or
  triggers and a snapshot needs to made; but the Workflow itself didn't change.
  """
  @spec touch(t()) :: Ecto.Changeset.t(t())
  def touch(workflow) do
    workflow
    |> change()
    |> force_change(:updated_at, DateTime.utc_now(:second))
    |> optimistic_lock(:lock_version)
  end
end
