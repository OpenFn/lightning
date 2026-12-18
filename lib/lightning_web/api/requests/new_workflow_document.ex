defmodule LightningWeb.API.Requests.NewWorkflowDocument do
  @moduledoc """
  The attributes of `POST /api/projects/:project_id/workflows` from
  `2026-12-01`: a whole workflow with its triggers, jobs and edges, each id of
  the client's choosing. The flat `2022-03-01` body is read in
  `LightningWeb.API.WorkflowsController`.

  The API's own rules sit here: the keys, their types, the fields it
  requires, an edge's target, and one id per record across the document. The
  rest is the domain's, in `Lightning.Workflows.change_new_workflow/3`: names
  in use, the graph, credentials.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias LightningWeb.API.Errors
  alias LightningWeb.API.Types

  defmodule ResponseConfig do
    @moduledoc "A webhook trigger's `webhook_response_config`."
    use Ecto.Schema

    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :success_code, Types.Integer
      field :error_code, Types.Integer
    end

    @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
    def changeset(config, params),
      do: cast(config, params, [:success_code, :error_code])
  end

  defmodule Trigger do
    @moduledoc "One of the document's `triggers`."
    use Ecto.Schema

    import Ecto.Changeset

    alias LightningWeb.API.Requests.NewWorkflowDocument.ResponseConfig

    @primary_key false
    embedded_schema do
      field :id, Types.UUID

      field :type, Ecto.Enum,
        values: Ecto.Enum.values(Lightning.Workflows.Trigger, :type)

      field :enabled, Types.Boolean
      field :cron_expression, :string
      field :cron_cursor_job_id, Types.UUID
      field :comment, :string
      field :custom_path, :string

      field :webhook_reply, Ecto.Enum,
        values: Ecto.Enum.values(Lightning.Workflows.Trigger, :webhook_reply)

      embeds_one :webhook_response_config, ResponseConfig
    end

    @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
    def changeset(trigger, params) do
      trigger
      |> cast(params, __schema__(:fields) -- __schema__(:embeds))
      |> cast_embed(:webhook_response_config)
      |> validate_required(:id)
    end
  end

  defmodule Job do
    @moduledoc "One of the document's `jobs`."
    use Ecto.Schema

    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :id, Types.UUID
      field :name, :string
      field :adaptor, :string
      field :body, :string
      field :project_credential_id, Types.UUID
      field :keychain_credential_id, Types.UUID
    end

    @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
    def changeset(job, params) do
      job
      |> cast(params, __schema__(:fields))
      |> validate_required(:id)
      # Worded as the job's own changeset words them.
      |> validate_required(:name, message: "job name can't be blank")
      |> validate_required(:body, message: "job body can't be blank")
    end
  end

  defmodule Edge do
    @moduledoc "One of the document's `edges`."
    use Ecto.Schema

    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :id, Types.UUID
      field :source_trigger_id, Types.UUID
      field :source_job_id, Types.UUID
      field :target_job_id, Types.UUID

      field :condition_type, Ecto.Enum,
        values: Ecto.Enum.values(Lightning.Workflows.Edge, :condition_type)

      field :condition_expression, :string
      field :condition_label, :string
      field :enabled, Types.Boolean
    end

    # Every edge leads to a job. The stored edge lets its target go, for an
    # edge whose job is deleted under it, but a new one never starts so.
    @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
    def changeset(edge, params) do
      edge
      |> cast(params, __schema__(:fields))
      |> validate_required([:condition_type, :target_job_id])
    end
  end

  @primary_key false
  embedded_schema do
    # data.id, which Request.document/3 puts here: it is one of the ids
    # validate_distinct_ids/1 compares.
    field :id, :binary_id, virtual: true

    field :name, :string
    field :concurrency, Types.Integer
    field :enable_job_logs, Types.Boolean
    field :positions, :map

    embeds_many :triggers, Trigger
    embeds_many :jobs, Job
    embeds_many :edges, Edge
  end

  @doc false
  def operation_id, do: "createProjectWorkflow"

  @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
  def changeset(request, params) do
    request
    |> cast(params, [:name, :concurrency, :enable_job_logs, :positions])
    |> cast_embed(:triggers)
    |> cast_embed(:jobs)
    |> cast_embed(:edges)
    |> validate_required(:name)
    |> validate_distinct_ids()
  end

  # One id names one record in the whole document. Each table's key alone
  # would let a job take a trigger's id, which the workflow editor can't draw:
  # it keys nodes and positions by id. The later one gets a `duplicate`
  # entry, worded as for two jobs with one id.
  defp validate_distinct_ids(changeset) do
    seen = if id = changeset.data.id, do: %{id => [:data, :id]}, else: %{}

    {changeset, _seen} =
      Enum.reduce([:triggers, :jobs, :edges], {changeset, seen}, &distinct/2)

    changeset
  end

  defp distinct(key, {changeset, seen}) do
    case Map.fetch(changeset.changes, key) do
      {:ok, children} ->
        {children, seen} =
          children
          |> Enum.with_index()
          |> Enum.map_reduce(seen, fn {child, index}, seen ->
            mark_duplicate(child, seen, [:data, :attributes, key, index])
          end)

        {%{
           changeset
           | changes: Map.put(changeset.changes, key, children),
             valid?: changeset.valid? and Enum.all?(children, & &1.valid?)
         }, seen}

      :error ->
        {changeset, seen}
    end
  end

  defp mark_duplicate(child, seen, place) do
    case get_field(child, :id) do
      nil ->
        {child, seen}

      id when is_map_key(seen, id) ->
        {add_error(child, :id, "names the same id as %{earlier}",
           code: :duplicate,
           earlier: Errors.pointer(Map.fetch!(seen, id))
         ), seen}

      id ->
        {child, Map.put(seen, id, place)}
    end
  end
end
