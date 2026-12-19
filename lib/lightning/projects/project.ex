defmodule Lightning.Projects.Project do
  @moduledoc """
  Project model
  """
  use Lightning.Schema

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectOauthClient
  alias Lightning.Projects.ProjectUser
  alias Lightning.Workflows.Workflow

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: Ecto.UUID.t() | nil,
          project_users: [ProjectUser.t()] | Ecto.Association.NotLoaded.t()
        }

  @type retention_policy_type :: :retain_all | :retain_with_errors | :erase_all

  schema "projects" do
    field :name, :string
    field :allow_support_access, :boolean, default: false
    field :concurrency, :integer
    field :description, :string
    field :scheduled_deletion, :utc_datetime
    field :requires_mfa, :boolean, default: false

    field :retention_policy, Ecto.Enum,
      values: [:retain_all, :retain_with_errors, :erase_all],
      default: :retain_all

    field :history_retention_period, :integer
    field :dataclip_retention_period, :integer

    field :color, :string
    field :env, :string

    field :raw_name, :string, virtual: true

    field :starting_dataclip_id, :binary_id, virtual: true

    belongs_to :parent, __MODULE__, type: :binary_id

    has_many :project_users, ProjectUser
    has_many :users, through: [:project_users, :user]
    has_many :project_oauth_clients, ProjectOauthClient
    has_many :oauth_clients, through: [:project_oauth_clients, :oauth_client]
    has_many :sandboxes, __MODULE__, foreign_key: :parent_id

    has_many :workflows, Workflow, where: [deleted_at: nil]
    has_many :jobs, through: [:workflows, :jobs]

    has_many :channels, Lightning.Channels.Channel

    has_many :project_credentials, ProjectCredential
    has_many :credentials, through: [:project_credentials, :credential]

    has_many :keychain_credentials, Lightning.Credentials.KeychainCredential

    has_many :collections, Lightning.Collections.Collection

    timestamps()
  end

  @spec data_retention_options() :: [pos_integer(), ...]
  def data_retention_options do
    [7, 14, 30, 90, 180, 365]
  end

  @doc false
  # TODO: schedule_deletion shouldn't be changed by user input
  def changeset(project, attrs) do
    project
    |> cast(attrs, [
      :id,
      :name,
      :concurrency,
      :description,
      :scheduled_deletion,
      :requires_mfa,
      :retention_policy,
      :history_retention_period,
      :dataclip_retention_period,
      :allow_support_access,
      :parent_id,
      :color,
      :env
    ])
    |> validate_required([:name])
    |> set_default_env_for_root_projects()
    |> validate()
  end

  defp set_default_env_for_root_projects(changeset) do
    parent_id = get_field(changeset, :parent_id)
    env = get_field(changeset, :env)

    if is_nil(parent_id) && is_nil(env) do
      put_change(changeset, :env, "main")
    else
      changeset
    end
  end

  def validate(changeset) do
    changeset
    |> validate_length(:description, max: 240)
    |> validate_length(:name, max: 255)
    |> validate_format(:name, ~r/^[a-z\-\d]+$/)
    # The column is a Postgres integer: a larger value fails the write.
    |> validate_number(:concurrency,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 2_147_483_647
    )
    |> clear_dataclip_retention_when_erasing_all()
    |> maybe_validate_dataclip_retention_period()
    |> validate_inclusion(:history_retention_period, data_retention_options())
    |> validate_inclusion(:dataclip_retention_period, data_retention_options())
    |> validate_format(
      :color,
      ~r/^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{3}|[A-Fa-f0-9]{8})$/,
      message: "must be hex",
      allow_nil: true
    )
    |> validate_format(:env, ~r/^[a-z0-9][a-z0-9_-]{0,31}$/,
      message: "must be a short slug",
      allow_nil: true
    )
    |> unique_constraint(:name, name: "projects_unique_child_name")
    |> disallow_self_parent()
  end

  defp disallow_self_parent(%{data: %{id: nil}} = changeset), do: changeset

  defp disallow_self_parent(changeset) do
    if get_field(changeset, :parent_id) == changeset.data.id,
      do: add_error(changeset, :parent_id, "cannot be self", code: :not_allowed),
      else: changeset
  end

  @doc """
  Changeset for forms that accept a human-friendly `:raw_name` and derive
  the URL-safe `:name` automatically.
  """
  def form_changeset(project, attrs) do
    project
    |> cast(attrs, [
      :id,
      :raw_name,
      :concurrency,
      :description,
      :scheduled_deletion,
      :requires_mfa,
      :retention_policy,
      :history_retention_period,
      :dataclip_retention_period,
      :allow_support_access,
      :parent_id,
      :color,
      :env
    ])
    |> validate_required([:raw_name])
    |> derive_name_from_raw_name()
    |> validate_required([:name])
    |> set_default_env_for_root_projects()
    |> validate()
  end

  @doc """
  Like `form_changeset/2` but also casts the `:project_users` association.
  """
  def form_with_users_changeset(project, attrs) do
    project
    |> cast(attrs, [
      :id,
      :raw_name,
      :description,
      :concurrency,
      :parent_id,
      :color,
      :env,
      :allow_support_access,
      :requires_mfa,
      :retention_policy,
      :history_retention_period,
      :dataclip_retention_period
    ])
    |> validate_required([:raw_name])
    |> derive_name_from_raw_name()
    |> validate_required([:name])
    |> cast_assoc(:project_users, required: true, sort_param: :users_sort)
    |> set_default_env_for_root_projects()
    |> validate()
    |> validate_project_owner()
  end

  defp derive_name_from_raw_name(changeset) do
    case get_change(changeset, :raw_name) do
      nil -> changeset
      raw -> put_change(changeset, :name, Lightning.Helpers.url_safe_name(raw))
    end
  end

  @doc """
  Returns a display name for the project.

  Walks up the loaded parent chain to build the full path,
  e.g. `"root:child:grandchild"`. Stops when parent is nil or not loaded.
  """
  @spec display_name(t()) :: String.t()
  def display_name(%__MODULE__{} = project) do
    names = ancestor_names(project, [])

    case names do
      [single] -> single
      names -> Enum.join(names, "/")
    end
  end

  defp ancestor_names(
         %__MODULE__{parent: %__MODULE__{} = parent, name: name},
         acc
       ) do
    ancestor_names(parent, [name | acc])
  end

  defp ancestor_names(%__MODULE__{name: name}, acc) do
    [name | acc]
  end

  @doc """
  Returns `true` if the project is a sandbox (i.e. `parent_id` is a UUID),
  `false` otherwise.
  """
  @spec sandbox?(t()) :: boolean()
  def sandbox?(%__MODULE__{parent_id: pid}) when is_binary(pid), do: true
  def sandbox?(_), do: false

  # A project that erases every input and output keeps no dataclips, so a
  # dataclip period means nothing: whenever a retention setting changes and the
  # policy is `erase_all`, the period is cleared rather than refused, as the
  # settings page has always done. Only then, so a save that touches no
  # retention setting never clears one, emails admins or records an event.
  @retention_fields [
    :retention_policy,
    :history_retention_period,
    :dataclip_retention_period
  ]

  defp clear_dataclip_retention_when_erasing_all(changeset) do
    if get_field(changeset, :retention_policy) == :erase_all and
         Enum.any?(@retention_fields, &Map.has_key?(changeset.changes, &1)),
       do: put_change(changeset, :dataclip_retention_period, nil),
       else: changeset
  end

  defp maybe_validate_dataclip_retention_period(changeset) do
    if get_change(changeset, :history_retention_period) ||
         get_change(changeset, :dataclip_retention_period) do
      validate_dataclip_retention_period(changeset)
    else
      changeset
    end
  end

  defp validate_dataclip_retention_period(changeset) do
    history_retention_period = get_field(changeset, :history_retention_period)

    changeset =
      if is_nil(history_retention_period) do
        put_change(changeset, :dataclip_retention_period, nil)
      else
        changeset
      end

    dataclip_retention_period = get_field(changeset, :dataclip_retention_period)

    changeset =
      if dataclip_retention_period do
        validate_required(changeset, [:history_retention_period])
      else
        changeset
      end

    if changeset.valid? and is_integer(dataclip_retention_period) and
         dataclip_retention_period > history_retention_period do
      add_error(
        changeset,
        :dataclip_retention_period,
        "dataclip retention period must be less or equal to the history retention period",
        code: :out_of_range
      )
    else
      changeset
    end
  end

  @doc """
  Changeset to validate a project deletion request, the user must enter the
  projects name to confirm.
  """
  def deletion_changeset(project, attrs) do
    project
    |> cast(attrs, [:name])
    |> validate_confirmation(:name, message: "doesn't match the project name")
  end

  def project_with_users_changeset(project, attrs) do
    project
    |> cast(attrs, [
      :id,
      :name,
      :description,
      :concurrency,
      :parent_id,
      :color,
      :env,
      :allow_support_access,
      :requires_mfa,
      :retention_policy,
      :history_retention_period,
      :dataclip_retention_period
    ])
    |> validate_required([:name])
    |> cast_assoc(:project_users, required: true, sort_param: :users_sort)
    |> set_default_env_for_root_projects()
    |> validate()
    |> validate_project_owner()
    |> write_owner_last()
    |> unique_constraint(:id, name: :projects_pkey)
  end

  # Children are written in list order and the one-owner index can't be
  # deferred, so an ownership handover only succeeds if the old owner's
  # demotion reaches the database before the new owner's row. A new project
  # has no owner to demote, so its members keep the order they were given.
  defp write_owner_last(%{data: %{__meta__: %{state: :built}}} = changeset),
    do: changeset

  defp write_owner_last(changeset) do
    case get_change(changeset, :project_users) do
      nil ->
        changeset

      project_users ->
        {owners, others} =
          Enum.split_with(project_users, fn project_user ->
            project_user.action in [:insert, :update] and
              get_field(project_user, :role) == :owner
          end)

        put_change(changeset, :project_users, others ++ owners)
    end
  end

  defp validate_project_owner(changeset) do
    changeset
    |> get_assoc(:project_users)
    |> Enum.count(fn project_user ->
      project_user.action != :delete and
        get_field(project_user, :role) == :owner
    end)
    |> case do
      1 ->
        changeset

      0 ->
        add_error(
          changeset,
          :owner,
          "Every project must have exactly one owner.",
          code: :one_owner
        )

      _more_than_1 ->
        add_error(changeset, :owner, "A project can have only one owner.",
          code: :one_owner
        )
    end
  end
end
