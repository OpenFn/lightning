defmodule Lightning.Projects do
  @moduledoc """
  The Projects context.
  """

  use Oban.Worker,
    queue: :background,
    max_attempts: 1

  import Ecto.Query, warn: false

  alias Ecto.Multi
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserNotifier
  alias Lightning.Accounts.UserToken
  alias Lightning.Config
  alias Lightning.ExportUtils
  alias Lightning.Invocation.Dataclip
  alias Lightning.Invocation.Step
  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.Audit
  alias Lightning.Projects.Events
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectOauthClient
  alias Lightning.Projects.ProjectUser
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.RunStep
  alias Lightning.Scope
  alias Lightning.Services.AccountHook
  alias Lightning.Services.ProjectHook
  alias Lightning.Storage.ProjectFileDefinition
  alias Lightning.VersionControl.ProjectRepoConnection
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Snapshot
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.YamlFormat.V2
  alias Lightning.WorkOrder

  require Logger

  @doc """
  Maximum depth bound applied to every `parent_id` walk in this module's
  recursive CTEs. Derived as `max_sandbox_nesting_depth() + 1` so the CTE
  bound is always one hop above the deepest legitimate project. A real
  cycle has no root and exhausts the buffer hop instead of looping until
  Postgres' `statement_timeout` fires.
  """
  @spec max_project_tree_depth() :: pos_integer()
  def max_project_tree_depth,
    do: Lightning.Config.max_sandbox_nesting_depth() + 1

  @doc """
  Depth of a project in the parent tree. Roots return 0, a direct child
  sandbox returns 1, and so on. Bounded by `max_project_tree_depth/0`.
  """
  @spec depth_of(Ecto.UUID.t()) :: non_neg_integer()
  def depth_of(project_id) when is_binary(project_id) do
    length(list_ancestors(project_id)) - 1
  end

  defmodule ProjectOverviewRow do
    @moduledoc """
    Represents a summarized view of a project for a user, used in the project overview table.
    """
    defstruct [
      :id,
      :name,
      :role,
      :workflows_count,
      :collaborators_count,
      :last_updated_at
    ]
  end

  defmodule ProjectTreeItem do
    @moduledoc """
    A node in a user-visible project tree. Carries only the fields needed
    to render the tree, with `parent_id` shaped for display (`nil` at the
    user's access roots, the nearest visible ancestor for descendants).
    `sandbox?` reflects the underlying DB shape (true when the project has
    a real `parent_id` in the database, regardless of where the user's
    access root sits) so the picker can pick the right icon for a sandbox
    surfaced as an access root. Not a persistable record.
    """

    @type t :: %__MODULE__{
            id: Ecto.UUID.t(),
            name: String.t(),
            color: String.t() | nil,
            parent_id: Ecto.UUID.t() | nil,
            sandbox?: boolean()
          }

    defstruct [:id, :name, :color, :parent_id, :sandbox?]
  end

  defdelegate subscribe, to: Events

  def get_projects_overview(user, opts \\ [])

  def get_projects_overview(%User{id: user_id, support_user: true}, opts) do
    support_projects =
      from(p in Project,
        left_join: w in assoc(p, :workflows),
        left_join: pu_all in assoc(p, :project_users),
        where:
          p.allow_support_access and is_nil(w.deleted_at) and is_nil(p.parent_id),
        group_by: [p.id],
        select: %ProjectOverviewRow{
          id: p.id,
          name: p.name,
          role: fragment("'support' as role"),
          workflows_count: count(w.id, :distinct),
          collaborators_count: count(pu_all.user_id, :distinct),
          last_updated_at: max(w.updated_at)
        }
      )
      |> Repo.all()

    user_projects =
      user_id
      |> projects_overview_query()
      |> Repo.all()

    {sort_key, sort_direction} = Keyword.get(opts, :order_by, {:name, :asc})

    [user_projects, support_projects]
    |> Enum.concat()
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&overview_sort_key(&1, sort_key), sort_direction)
  end

  def get_projects_overview(%User{id: user_id}, opts) do
    order_by = Keyword.get(opts, :order_by, {:name, :asc})

    user_id
    |> projects_overview_query()
    |> order_by(^dynamic_order_by(order_by))
    |> Repo.all()
  end

  # `Enum.sort_by/3` with `:asc`/`:desc` does structural term comparison, which
  # on `DateTime` structs orders by struct keys (day before month before year),
  # not chronologically. Map datetime keys to unix microseconds so the sort
  # is chronological at month boundaries. The leading sentinel (`0` for nil,
  # `1` for present) keeps nil rows cleanly separate from a hypothetical
  # `~U[1970-01-01]` row, so the two can never tie at the comparator.
  defp overview_sort_key(row, sort_key) do
    case Map.get(row, sort_key) do
      nil -> {0, 0}
      %DateTime{} = dt -> {1, DateTime.to_unix(dt, :microsecond)}
      other -> {1, other}
    end
  end

  defp projects_overview_query(user_id) do
    from(p in Project,
      left_join: w in assoc(p, :workflows),
      inner_join: pu in assoc(p, :project_users),
      left_join: pu_all in assoc(p, :project_users),
      where:
        pu.user_id == ^user_id and is_nil(w.deleted_at) and is_nil(p.parent_id),
      group_by: [p.id, pu.role],
      select: %ProjectOverviewRow{
        id: p.id,
        name: p.name,
        role: pu.role,
        workflows_count: count(w.id, :distinct),
        collaborators_count: count(pu_all.user_id, :distinct),
        last_updated_at: max(w.updated_at)
      }
    )
  end

  defp dynamic_order_by({:name, :asc}),
    do: {:asc_nulls_last, dynamic([p], field(p, :name))}

  defp dynamic_order_by({:name, :desc}),
    do: {:desc_nulls_last, dynamic([p], field(p, :name))}

  defp dynamic_order_by({:last_updated_at, :asc}),
    do: {:asc_nulls_last, dynamic([_p, w, _pu, _pu_all], max(w.updated_at))}

  defp dynamic_order_by({:last_updated_at, :desc}),
    do: {:desc_nulls_last, dynamic([_p, w, _pu, _pu_all], max(w.updated_at))}

  @doc """
  Perform, when called with %{"type" => "purge_deleted"}
  will find projects that are ready for permanent deletion and purge them.
  """
  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"project_id" => project_id, "type" => "purge_deleted"}
      }) do
    case get_project(project_id) do
      nil ->
        :ok

      project ->
        # Return the error rather than swallowing it, so a purge that can't
        # complete shows up as a failed job instead of reporting success.
        with {:ok, _project} <- delete_project(project), do: :ok
    end
  end

  def perform(%Oban.Job{args: %{"type" => "purge_deleted"}}) do
    jobs =
      from(p in Project,
        where: p.scheduled_deletion <= ago(0, "second")
      )
      |> Repo.all()
      |> Enum.map(fn project ->
        new(%{project_id: project.id, type: "purge_deleted"}, max_attempts: 3)
      end)

    Oban.insert_all(Lightning.Oban, jobs)

    :ok
  end

  def perform(%Oban.Job{
        args: %{"project_id" => project_id, "type" => "data_retention"}
      }) do
    project = get_project!(project_id)
    delete_history_for(project)
    delete_channel_history_for(project)
    wipe_dataclips_for(project)
    remove_expired_files_for(project)

    :ok
  end

  def perform(%Oban.Job{args: %{"type" => "data_retention"}}) do
    jobs =
      list_projects_having_history_retention()
      |> Enum.map(fn project ->
        new(%{project_id: project.id, type: "data_retention"}, max_attempts: 3)
      end)

    Oban.insert_all(Lightning.Oban, jobs)

    :ok
  end

  @doc """
  Returns the list of projects.

  ## Examples

      iex> list_projects()
      [%Project{}, ...]

  """
  def list_projects do
    Repo.all(from(p in Project, order_by: p.name))
  end

  @doc """
  Lists all projects that have history retention
  """
  @spec list_projects_having_history_retention() :: [] | [Project.t(), ...]
  def list_projects_having_history_retention do
    Repo.all(from(p in Project, where: not is_nil(p.history_retention_period)))
  end

  @doc """
  Fetches a project by id (root **or** sandbox) and preloads its direct `:parent`.

  Raises `Ecto.NoResultsError` if no project with the given id exists.
  """
  @spec get_project!(Ecto.UUID.t()) :: Project.t()
  def get_project!(id), do: Repo.get!(Project, id) |> Repo.preload(:parent)

  @doc """
  Fetches a project by id (root **or** sandbox) and preloads its direct `:parent`.

  Returns `nil` if no project with the given id exists.
  """
  @spec get_project(Ecto.UUID.t()) :: Project.t() | nil
  def get_project(id) do
    case Repo.get(Project, id) do
      nil -> nil
      p -> Repo.preload(p, :parent)
    end
  end

  @doc """
  Gets the project associated with a run.
  Traverses Run → WorkOrder → Workflow → Project.

  Returns nil if the run is not associated with a project.

  ## Examples

      iex> get_project_for_run(run)
      %Project{id: "...", env: "production", ...}

      iex> get_project_for_run(orphaned_run)
      nil
  """
  @spec get_project_for_run(Run.t()) :: Project.t() | nil
  def get_project_for_run(%Run{} = run) do
    from(p in Ecto.assoc(run, [:work_order, :workflow, :project]))
    |> Repo.one()
  end

  @doc """
  Returns the **root ancestor** of a project.

  Uses `preload_ancestors/1` (one recursive CTE) and then walks the loaded
  `:parent` chain in memory, so the cost is one round trip regardless of
  how deep `project` sits in its workspace. The returned root carries
  `parent: nil` (it has no parent in the database); intermediate ancestors
  remain on the chain in case the caller wants them.
  """
  @spec root_of(Project.t()) :: Project.t()
  def root_of(%Project{parent_id: nil} = project), do: project

  def root_of(%Project{} = project) do
    project
    |> preload_ancestors()
    |> walk_to_root()
  end

  defp walk_to_root(%Project{parent: %Project{} = parent}),
    do: walk_to_root(parent)

  defp walk_to_root(%Project{} = project), do: project

  @doc """
  Preloads the full ancestor chain on a project's `:parent` association,
  so that `Project.display_name/1` can walk to the root.

  Fetches the entire chain in a single recursive CTE query.
  """
  @spec preload_ancestors(Project.t()) :: Project.t()
  def preload_ancestors(%Project{parent_id: nil} = p), do: p

  def preload_ancestors(%Project{parent: %Project{} = parent} = p) do
    %{p | parent: preload_ancestors(parent)}
  end

  def preload_ancestors(%Project{parent_id: parent_id} = p)
      when is_binary(parent_id) do
    ancestors_by_id =
      parent_id
      |> list_ancestors()
      |> Map.new(&{&1.id, &1})

    %{p | parent: nest_ancestors(parent_id, ancestors_by_id)}
  end

  defp list_ancestors(start_id) do
    max_depth = max_project_tree_depth()

    initial =
      from(p in Project,
        where: p.id == ^start_id,
        select: %{id: p.id, parent_id: p.parent_id, depth: 0}
      )

    recursion =
      from(p in Project,
        join: a in "ancestors",
        on: a.parent_id == p.id,
        where: a.depth < ^max_depth,
        select: %{id: p.id, parent_id: p.parent_id, depth: a.depth + 1}
      )

    from(p in Project, inner_join: a in "ancestors", on: a.id == p.id)
    |> recursive_ctes(true)
    |> with_cte("ancestors", as: ^union_all(initial, ^recursion))
    |> Repo.all()
  end

  defp nest_ancestors(nil, _by_id), do: nil

  defp nest_ancestors(id, by_id) do
    case Map.get(by_id, id) do
      nil -> nil
      project -> %{project | parent: nest_ancestors(project.parent_id, by_id)}
    end
  end

  @doc """
  Returns true if `child_project` is a descendant of `parent_project`.

  Walks up the parent chain using preloaded `:parent` associations to determine
  if `child_project` has `parent_project` anywhere in its ancestry.

  ## Parameters
  - `child_project`: The project to check (must have `:parent` preloaded)
  - `parent_project`: The potential parent/ancestor project
  - `root_project`: Optional root project to use as stopping condition

  ## Examples
      iex> Projects.descendant_of?(sandbox, parent_project)
      true

      iex> Projects.descendant_of?(sibling, parent_project)
      false
  """
  @spec descendant_of?(Project.t(), Project.t(), Project.t() | nil) ::
          boolean()
  def descendant_of?(child_project, parent_project, root_project \\ nil) do
    root = root_project || root_of(child_project)

    cond do
      child_project.parent_id == parent_project.id ->
        true

      child_project.parent_id == root.id or is_nil(child_project.parent_id) ->
        false

      true ->
        descendant_of?(child_project.parent, parent_project, root)
    end
  end

  @doc """
  Should input or output dataclips be saved for runs in this project?
  """
  def save_dataclips?(id) do
    from(
      p in Project,
      where: p.id == ^id,
      select: p.retention_policy
    )
    |> Repo.one!()
    |> case do
      :retain_all -> true
      :erase_all -> false
    end
  end

  @doc """
  Gets a single project_user.

  Raises `Ecto.NoResultsError` if the ProjectUser does not exist.

  ## Examples

      iex> get_project_user!(123)
      %ProjectUser{}

      iex> get_project_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_project_user!(id, opts \\ []) do
    include = Keyword.get(opts, :include, [])
    ProjectUser |> Repo.get!(id) |> Repo.preload(include)
  end

  @doc """
  Gets a project user by id only when it belongs to `project`.

  Returns `nil` for a malformed, missing, or cross-project id. Use this instead
  of `get_project_user!/2` whenever the id comes from client input scoped to a
  project in the URL, so an action can't reach a membership in another project.
  """
  @spec get_project_user_for_project(term(), Project.t(), keyword()) ::
          ProjectUser.t() | nil
  def get_project_user_for_project(id, project, opts \\ [])

  def get_project_user_for_project(id, %Project{id: project_id}, opts)
      when is_binary(id) do
    include = Keyword.get(opts, :include, [])

    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %ProjectUser{project_id: ^project_id} = project_user <-
           Repo.get(ProjectUser, uuid) do
      Repo.preload(project_user, include)
    else
      _ -> nil
    end
  end

  def get_project_user_for_project(_id, _project, _opts), do: nil

  @spec get_project_user(Ecto.UUID.t()) :: ProjectUser.t() | nil
  def get_project_user(id) when is_binary(id), do: Repo.get(ProjectUser, id)

  @spec get_project_user(project :: Project.t(), user :: User.t()) ::
          ProjectUser.t() | nil
  def get_project_user(%Project{id: project_id}, %User{id: user_id}) do
    from(pu in ProjectUser,
      join: p in assoc(pu, :project),
      on: p.id == ^project_id,
      join: u in assoc(pu, :user),
      on: u.id == ^user_id,
      preload: [:user, :project]
    )
    |> Repo.one()
  end

  @spec get_project_user(project_id :: binary(), user :: User.t()) ::
          ProjectUser.t() | nil
  def get_project_user(project_id, %User{} = user) when is_binary(project_id) do
    get_project_user(%Project{id: project_id}, user)
  end

  @doc """
  Gets a single project with its members via `project_users`.

  Raises `Ecto.NoResultsError` if the Project does not exist.

  ## Examples

      iex> get_project_with_users!(123)
      %Project{project_users: [%ProjectUser{user: %User{}}]}

      iex> get_project_with_users!(456)
      ** (Ecto.NoResultsError)

  """
  def get_project_with_users!(id) do
    from(p in Project, where: p.id == ^id, preload: [project_users: :user])
    |> Repo.one!()
  end

  @doc """
  Get all project users for a given project
  """
  def get_project_users!(id) do
    from(pu in ProjectUser,
      join: u in assoc(pu, :user),
      where: pu.project_id == ^id,
      order_by: u.first_name,
      preload: [:project, user: u]
    )
    |> Repo.all()
  end

  @doc """
  A page of a project's members, sorted by first name, each with its user
  loaded. A project with no members, or no such project, is an empty page.
  """
  @spec paginate_project_members(Ecto.UUID.t(), keyword() | map()) ::
          Scrivener.Page.t()
  def paginate_project_members(project_id, page) do
    from(pu in ProjectUser,
      join: u in assoc(pu, :user),
      where: pu.project_id == ^project_id,
      order_by: [asc: u.first_name, asc: u.last_name, asc: u.id],
      preload: [user: u]
    )
    |> Repo.paginate(page)
  end

  @doc """
  The membership of the user `user_id` in the project `project_id`, with its
  user and project loaded.
  """
  @spec get_project_member(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ProjectUser.t()} | {:error, :not_found}
  def get_project_member(project_id, user_id) do
    from(pu in ProjectUser,
      where: pu.project_id == ^project_id and pu.user_id == ^user_id,
      preload: [:user, :project]
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      project_user -> {:ok, project_user}
    end
  end

  @doc """
  Adds `user` to `project` with `role`, emailing them when `notify` is true.

  Returns the new membership, with its user loaded.
  """
  @spec add_project_member(
          Project.t(),
          User.t(),
          atom() | String.t(),
          Lightning.Actor.t(),
          boolean()
        ) :: {:ok, ProjectUser.t()} | {:error, Ecto.Changeset.t()}
  def add_project_member(
        %Project{} = project,
        %User{} = user,
        role,
        actor,
        notify
      ) do
    with {:ok, _members} <-
           add_project_users(
             project,
             [%{user_id: user.id, role: role}],
             actor,
             notify
           ) do
      get_project_member(project.id, user.id)
    end
  end

  @doc """
  Changes the role of `project_user`, recording the change against `actor`.
  A role equal to the current one writes nothing and returns
  `{:ok, project_user}` unchanged.
  """
  @spec change_project_member_role(
          ProjectUser.t(),
          atom() | String.t(),
          Lightning.Actor.t()
        ) :: {:ok, ProjectUser.t()} | {:error, Ecto.Changeset.t()}
  def change_project_member_role(%ProjectUser{} = project_user, role, actor) do
    if to_string(project_user.role) == to_string(role) do
      {:ok, project_user}
    else
      project = Repo.get!(Project, project_user.project_id)

      {project, params} =
        membership_params(project, [%{id: project_user.id, role: role}])

      with :ok <- still_member(project, project_user),
           {:ok, _project} <-
             update_project_with_users(project, params, actor, false),
           {:ok, _member} = found <-
             get_project_member(project_user.project_id, project_user.user_id) do
        found
      else
        {:error, :not_found} -> {:error, :concurrent_edit}
        error -> error
      end
    end
  end

  @doc """
  Removes `project_user` from its project, revoking the project's access to
  credentials they own and recording the removal against `actor`.

  Refuses, without raising, to remove the owner (`{:error, :owner}`), an admin
  removing themself (`{:error, :self}`), and an admin or owner of a sandbox's
  parent project from the sandbox (`{:error, :parent_admin}`).
  """
  @spec remove_project_member(ProjectUser.t(), Lightning.Actor.t()) ::
          {:ok, ProjectUser.t()}
          | {:error,
             :owner
             | :self
             | :parent_admin
             | :concurrent_edit
             | Ecto.Changeset.t()}
  def remove_project_member(%ProjectUser{} = project_user, actor) do
    project_user = Repo.preload(project_user, [:user, :project])

    cond do
      project_user.role == :owner ->
        {:error, :owner}

      match?(%User{}, actor) and actor.id == project_user.user_id and
          project_user.role == :admin ->
        {:error, :self}

      Project.sandbox?(project_user.project) and
          Sandboxes.parent_admin?(project_user.project, project_user.user) ->
        {:error, :parent_admin}

      true ->
        {project, params} =
          membership_params(project_user.project, [
            %{id: project_user.id, delete: true}
          ])

        with :ok <- still_member(project, project_user),
             {:ok, _project} <-
               update_project_with_users(project, params, actor, false),
             do: {:ok, project_user}
    end
  end

  # `membership_params/2` re-reads the members, so a row another request
  # removed since `project_user` was read is missing from them.
  defp still_member(%Project{project_users: project_users}, project_user) do
    if Enum.any?(project_users, &(&1.id == project_user.id)),
      do: :ok,
      else: {:error, :concurrent_edit}
  end

  @doc """
  Lists emails of users with `:owner` or `:admin` roles in the project
  """
  @spec list_project_admin_emails(Ecto.UUID.t()) :: [String.t(), ...] | []
  def list_project_admin_emails(id) do
    from(pu in ProjectUser,
      join: u in assoc(pu, :user),
      where: pu.project_id == ^id and pu.role in ^[:admin, :owner],
      select: u.email
    )
    |> Repo.all()
  end

  @doc """
  Creates a project, recording `actor` as having created it and added each of
  its initial members.

  ## Options

    * `:notify` - email each initial member that they were added (default `true`)

  ## Examples

      iex> create_project(%{field: value}, actor)
      {:ok, %Project{}}

      iex> create_project(%{field: bad_value}, actor)
      {:error, %Ecto.Changeset{}}

  """
  @spec create_project(map(), Lightning.Actor.t(), keyword()) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def create_project(attrs, actor, opts \\ []) do
    Repo.transact(fn ->
      with {:ok, project} <- ProjectHook.handle_create_project(attrs),
           project = Repo.preload(project, :project_users),
           {:ok, _events} <- record_creation(project, actor) do
        if Keyword.get(opts, :notify, true) do
          schedule_project_addition_emails(%Project{project_users: []}, project)
        end

        {:ok, project}
      end
    end)
    |> tap(fn result ->
      with {:ok, project} <- result, do: Events.project_created(project)
    end)
  end

  defp record_creation(project, actor) do
    Multi.new()
    |> Audit.derive_creation_events(project, actor)
    |> Repo.transaction()
    |> case do
      {:ok, events} -> {:ok, events}
      {:error, _operation, changeset, _changes_so_far} -> {:error, changeset}
    end
  end

  @doc """
  Creates a project `user` owns, as the dashboard does, from `attrs` with the
  string keys a request sends: `"name"`, as the person typed it, and
  `"description"`. Any other key is ignored.

  The project's name is the URL-safe form of `"name"`, `user` is its only
  member, as its owner, and as a root project it runs in `main`. No one is
  emailed.
  """
  @spec create_own_project(User.t(), map()) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def create_own_project(%User{} = user, attrs),
    do: create_project(own_project_attrs(user, attrs), user, notify: false)

  @doc """
  The changeset `create_own_project/2` would insert, to check `attrs` without
  creating anything.
  """
  @spec change_own_project(User.t(), map()) :: Ecto.Changeset.t()
  def change_own_project(%User{} = user, attrs),
    do:
      Project.project_with_users_changeset(
        %Project{},
        own_project_attrs(user, attrs)
      )

  defp own_project_attrs(user, attrs) do
    %{
      name: url_safe_name(attrs["name"]),
      description: attrs["description"],
      project_users: [%{user_id: user.id, role: :owner}]
    }
  end

  # A name that isn't a string is left for the changeset to refuse.
  defp url_safe_name(name) when is_binary(name),
    do: Lightning.Helpers.url_safe_name(name)

  defp url_safe_name(name), do: name

  @doc """
  Updates a project, recording an audit event for each audited field it
  changes in the same transaction.

  A refused audit event is `{:error, :audit_failed}`, not a changeset, so a
  form never renders it as the caller's mistake.

  Returns `{:error, :concurrent_edit}` when another request deleted the
  project while this one ran.

  ## Examples

      iex> update_project(project, %{field: new_value}, actor)
      {:ok, %Project{}}

      iex> update_project(project, %{field: bad_value}, actor)
      {:error, %Ecto.Changeset{}}

  """
  @spec update_project(Project.t(), map(), Lightning.Actor.t()) ::
          {:ok, Project.t()}
          | {:error, Ecto.Changeset.t() | :audit_failed | :concurrent_edit}
  def update_project(%Project{} = project, attrs, actor) do
    changeset =
      project
      |> Project.changeset(attrs)
      |> ProjectHook.handle_project_validation()

    Multi.new()
    |> Multi.update(:project, changeset, stale_error_field: :id)
    |> Audit.derive_events(changeset, actor)
    |> Repo.transaction()
    |> case do
      {:ok, %{project: updated_project}} ->
        broadcast_support_access_change(updated_project, changeset)

        if retention_setting_updated?(changeset) do
          send_data_retention_change_email(updated_project)
        end

        {:ok, updated_project}

      {:error, :project, %Ecto.Changeset{errors: [id: {_, stale: true}]}, _} ->
        {:error, :concurrent_edit}

      {:error, :project, changeset, _changes_so_far} ->
        {:error, changeset}

      {:error, _operation, _changeset, _changes_so_far} ->
        {:error, :audit_failed}
    end
  end

  @spec update_project_with_users(
          Project.t(),
          map(),
          Lightning.Actor.t(),
          boolean()
        ) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def update_project_with_users(
        %Project{} = project,
        attrs,
        actor,
        notify_users \\ true
      ) do
    project = Repo.preload(project, :project_users)

    changeset = Project.project_with_users_changeset(project, attrs)

    project
    |> membership_multi(changeset, actor)
    |> Audit.derive_events(changeset, actor)
    |> Repo.transaction()
    |> case do
      {:ok, %{project: updated_project, membership_changes: changes}} ->
        broadcast_membership_changes(updated_project.id, changes)
        broadcast_support_access_change(updated_project, changeset)

        if notify_users do
          schedule_project_addition_emails(project, updated_project)
        end

        {:ok, updated_project}

      {:error, :project, changeset, _changes_so_far} ->
        {:error, changeset}

      # Every other step — the audit trail, credential revocation — fails only
      # if the database itself is in trouble. Raising beats returning a shape
      # callers would render as a form changeset.
      {:error, operation, reason, _changes_so_far} ->
        raise "membership update failed at #{inspect(operation)}: #{inspect(reason)}"
    end
  end

  # A membership write submits the whole member list: `cast_assoc/3` only sees
  # the children the params name, and the owner validation runs over exactly
  # those, so members nobody is touching still have to be named. `rows` names
  # the members being changed — a row with an `:id` replaces that member's
  # entry, one without is a new member. The list is re-read from the database
  # because a caller's struct may carry an association that predates the rows
  # being submitted.
  @spec membership_params(Project.t(), [map()]) :: {Project.t(), map()}
  defp membership_params(%Project{} = project, rows) do
    project = Repo.preload(project, :project_users, force: true)

    {changed, added} = Enum.split_with(rows, &Map.has_key?(&1, :id))
    changed = Map.new(changed, &{&1.id, &1})

    members =
      Enum.map(project.project_users, fn %{id: id} ->
        Map.get(changed, id, %{id: id})
      end)

    {project, %{project_users: added ++ members}}
  end

  defp membership_multi(%Project{} = project, changeset, actor) do
    changes = membership_changes(changeset)

    Multi.new()
    |> Multi.update(:project, changeset)
    |> Multi.put(:membership_changes, changes)
    |> revoke_credentials_for_removed(project.id, changes)
    |> Audit.derive_membership_events(project.id, changes, actor)
  end

  # A member submitted unchanged arrives as a no-op `:update` child and
  # classifies as nothing.
  @spec membership_changes(Ecto.Changeset.t()) :: [{atom(), map()}]
  defp membership_changes(changeset) do
    changeset
    |> Ecto.Changeset.get_change(:project_users, [])
    |> Enum.flat_map(&classify_membership_change/1)
  end

  defp classify_membership_change(%Ecto.Changeset{action: :insert} = changeset) do
    [
      {:added,
       %{
         user_id: Ecto.Changeset.get_field(changeset, :user_id),
         role: Ecto.Changeset.get_field(changeset, :role)
       }}
    ]
  end

  defp classify_membership_change(%Ecto.Changeset{action: :update} = changeset) do
    case Ecto.Changeset.fetch_change(changeset, :role) do
      {:ok, role} ->
        [
          {:role_changed,
           %{
             user_id: Ecto.Changeset.get_field(changeset, :user_id),
             role: role,
             previous_role: changeset.data.role
           }}
        ]

      :error ->
        []
    end
  end

  defp classify_membership_change(%Ecto.Changeset{action: :delete} = changeset) do
    [
      {:removed, %{user_id: changeset.data.user_id, role: changeset.data.role}}
    ]
  end

  defp revoke_credentials_for_removed(multi, project_id, changes) do
    for {:removed, %{user_id: user_id}} <- changes, reduce: multi do
      multi ->
        Multi.delete_all(
          multi,
          {:revoke_project_credentials, user_id},
          user_project_credentials_query(project_id, user_id)
        )
    end
  end

  defp user_project_credentials_query(project_id, user_id) do
    from(pc in Lightning.Projects.ProjectCredential,
      join: c in Lightning.Credentials.Credential,
      on: c.id == pc.credential_id,
      where: c.user_id == ^user_id and pc.project_id == ^project_id
    )
  end

  defp broadcast_membership_changes(project_id, changes) do
    Enum.each(changes, &broadcast_membership_change(project_id, &1))
  end

  defp broadcast_membership_change(project_id, {:added, %{user_id: user_id}}),
    do: Events.project_user_added(project_id, user_id)

  defp broadcast_membership_change(
         project_id,
         {:role_changed, %{user_id: user_id}}
       ),
       do: Events.project_user_role_changed(project_id, user_id)

  defp broadcast_membership_change(project_id, {:removed, %{user_id: user_id}}),
    do: Events.project_user_removed(project_id, user_id)

  # Support access is the only standing a support user without a membership row
  # has on a project, so flipping it changes their permissions the way a role
  # change does a member's.
  defp broadcast_support_access_change(project, changeset) do
    if Ecto.Changeset.changed?(changeset, :allow_support_access) do
      Events.support_access_updated(project.id, project.allow_support_access)
    end
  end

  defp retention_setting_updated?(changeset) do
    Map.has_key?(changeset.changes, :history_retention_period) or
      Map.has_key?(changeset.changes, :dataclip_retention_period)
  end

  defp send_data_retention_change_email(updated_project) do
    users_query =
      from pu in Ecto.assoc(updated_project, :project_users),
        join: u in assoc(pu, :user),
        where: pu.role in ^[:admin, :owner],
        select: u

    users = Repo.all(users_query)

    Enum.each(users, fn user ->
      UserNotifier.send_data_retention_change_email(
        user,
        updated_project
      )
    end)
  end

  @notification_pref_fields [:failure_alert, :digest]

  @doc """
  Updates a single notification preference on a project user.

  Returns `:unchanged` when the submitted value casts equal to the current
  value, so callers can skip the success flash on a no-op submit.
  """
  @spec set_notification_pref(ProjectUser.t(), atom(), term()) ::
          {:ok, ProjectUser.t()} | {:error, Ecto.Changeset.t()} | :unchanged
  def set_notification_pref(%ProjectUser{} = project_user, field, value)
      when field in @notification_pref_fields do
    changeset = ProjectUser.changeset(project_user, %{field => value})

    cond do
      not changeset.valid? -> {:error, changeset}
      Ecto.Changeset.changed?(changeset, field) -> Repo.update(changeset)
      true -> :unchanged
    end
  end

  @spec add_project_users(
          Project.t(),
          [map(), ...],
          Lightning.Actor.t(),
          boolean()
        ) ::
          {:ok, [ProjectUser.t(), ...]} | {:error, Ecto.Changeset.t()}
  def add_project_users(project, project_users, actor, notify_users \\ true) do
    {project, params} = membership_params(project, project_users)

    with {:ok, updated_project} <-
           update_project_with_users(project, params, actor, notify_users) do
      {:ok, updated_project.project_users}
    end
  end

  defp schedule_project_addition_emails(old_project, updated_project) do
    existing_user_ids = Enum.map(old_project.project_users, & &1.user_id)

    emails =
      updated_project.project_users
      |> Enum.reject(fn pu -> pu.user_id in existing_user_ids end)
      |> Enum.map(fn pu ->
        UserNotifier.new(%{type: "project_addition", project_user_id: pu.id})
      end)

    Oban.insert_all(Lightning.Oban, emails)
  end

  @doc """
  Removes a collaborator from a project, revoking their project credentials,
  auditing the removal against `actor` and broadcasting the change.

  Refuses to remove the project owner, or an admin of the parent project from a
  sandbox — neither is expressible through the project form, so both raise.

  ## Parameters
    - `project_user`: The `ProjectUser` struct to be deleted
    - `actor`: The `User` removing them, recorded on the audit event

  ## Returns
    - The deleted `ProjectUser` struct
  """
  @spec delete_project_user!(ProjectUser.t(), User.t()) :: ProjectUser.t()
  def delete_project_user!(%ProjectUser{} = project_user, %User{} = actor) do
    project_user = Repo.preload(project_user, [:user, :project])

    if project_user.role == :owner do
      raise ArgumentError,
            "Cannot remove the owner of a project. Transfer ownership first."
    end

    if Project.sandbox?(project_user.project) and
         Lightning.Projects.Sandboxes.parent_admin?(
           project_user.project,
           project_user.user
         ) do
      raise ArgumentError,
            "Cannot remove a parent project admin from a sandbox"
    end

    {project, params} =
      membership_params(project_user.project, [
        %{id: project_user.id, delete: true}
      ])

    case update_project_with_users(project, params, actor, false) do
      {:ok, _project} ->
        project_user

      {:error, changeset} ->
        raise Ecto.InvalidChangesetError, action: :update, changeset: changeset
    end
  end

  @doc """
  Deletes a project and its related data, including workflows, work orders,
  steps, jobs, runs, triggers, project users, project credentials, and dataclips

  ## Examples

      iex> delete_project(project)
      {:ok, %Project{}}

      iex> delete_project(project)
      {:error, %Ecto.Changeset{}}

  """

  def delete_project(%Project{} = project) do
    Logger.debug(fn ->
      # coveralls-ignore-start
      "Deleting project ##{project.id}..."
      # coveralls-ignore-stop
    end)

    with {:ok, project} <- ProjectHook.handle_delete_project(project) do
      Logger.debug(fn ->
        # coveralls-ignore-start
        "Project ##{project.id} deleted."
        # coveralls-ignore-stop
      end)

      Events.project_deleted(project)

      {:ok, project}
    end
  end

  @spec delete_project_async(Project.t()) :: {:ok, Oban.Job.t()}
  def delete_project_async(project) do
    job = new(%{project_id: project.id, type: "purge_deleted"}, max_attempts: 3)

    {:ok, _} = Oban.insert(Lightning.Oban, job)
  end

  def project_runs_query(project) do
    from(att in Run,
      join: wo in assoc(att, :work_order),
      join: w in assoc(wo, :workflow),
      where: w.project_id == ^project.id
    )
  end

  def project_run_step_query(project) do
    from(as in RunStep,
      join: att in assoc(as, :run),
      join: wo in assoc(att, :work_order),
      join: w in assoc(wo, :workflow),
      where: w.project_id == ^project.id
    )
  end

  def project_workorders_query(project) do
    from(wo in WorkOrder,
      join: w in assoc(wo, :workflow),
      where: w.project_id == ^project.id
    )
  end

  def project_jobs_query(project) do
    from(j in Job,
      join: w in assoc(j, :workflow),
      where: w.project_id == ^project.id
    )
  end

  def project_steps_query(project) do
    from(s in Step,
      join: j in assoc(s, :job),
      join: w in assoc(j, :workflow),
      where: w.project_id == ^project.id
    )
  end

  def project_workflows_query(project) do
    from(w in Workflow, where: w.project_id == ^project.id)
  end

  def list_workflows(project) do
    project_workflows_query(project)
    |> Repo.all()
  end

  @spec project_users_query(atom | %{:id => any, optional(any) => any}) ::
          Ecto.Query.t()
  def project_users_query(project) do
    from(p in ProjectUser, where: p.project_id == ^project.id)
  end

  def project_credentials_query(project) do
    from(pc in ProjectCredential, where: pc.project_id == ^project.id)
  end

  def project_oauth_clients_query(project) do
    from(poc in ProjectOauthClient, where: poc.project_id == ^project.id)
  end

  def project_dataclips_query(project) do
    from(d in Dataclip, where: d.project_id == ^project.id)
  end

  def project_triggers_query(project) do
    from(tr in Trigger,
      join: w in assoc(tr, :workflow),
      where: w.project_id == ^project.id
    )
  end

  @doc """
  Returns a composable query that selects all descendant project IDs for the
  given list of project IDs. Walks the `parent_id` tree downward using a
  recursive CTE. The input IDs themselves are **not** included in the results.
  """
  @spec descendants_query([Ecto.UUID.t()]) :: Ecto.Query.t()
  def descendants_query(project_ids) when is_list(project_ids) do
    max_depth = max_project_tree_depth()

    initial =
      from(p in Project,
        where: p.parent_id in ^project_ids,
        select: %{id: p.id, depth: 0}
      )

    recursion =
      from(p in Project,
        join: d in "project_descendants",
        on: p.parent_id == d.id,
        where: d.depth < ^max_depth,
        select: %{id: p.id, depth: d.depth + 1}
      )

    "project_descendants"
    |> recursive_ctes(true)
    |> with_cte("project_descendants",
      as: ^union_all(initial, ^recursion)
    )
    |> select([d], type(d.id, Ecto.UUID))
  end

  @doc """
  Returns a flat list of descendant project IDs for the given project IDs.
  Convenience wrapper around `descendants_query/1`.
  """
  @spec descendant_ids([Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def descendant_ids([]), do: []

  def descendant_ids(project_ids) when is_list(project_ids) do
    descendants_query(project_ids) |> Repo.all()
  end

  @doc """
  Returns the topmost ancestor (root) project id for the given project. For a
  root project (`parent_id == nil`) returns its own id. Returns `nil` if the
  project does not exist.

  Used by the GitHub-sync guard to ensure no two projects sharing the same
  ultimate root claim the same `(repo, branch)` pair.
  """
  @spec root_id(Project.t() | Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def root_id(%Project{id: id, parent_id: nil}) when is_binary(id), do: id

  def root_id(%Project{id: id, parent_id: parent_id})
      when is_binary(parent_id) and is_binary(id) do
    root_id(id)
  end

  def root_id(project_id) when is_binary(project_id) do
    initial =
      from(p in Project,
        where: p.id == ^project_id,
        select: %{id: p.id, parent_id: p.parent_id}
      )

    recursion =
      from(p in Project,
        join: a in "project_chain",
        on: a.parent_id == p.id,
        select: %{id: p.id, parent_id: p.parent_id}
      )

    "project_chain"
    |> recursive_ctes(true)
    |> with_cte("project_chain", as: ^union_all(initial, ^recursion))
    |> where([c], is_nil(c.parent_id))
    |> select([c], type(c.id, Ecto.UUID))
    |> Repo.one()
  end

  @doc """
  Returns every descendant project of `project_id`, ordered by name.

  Unlike `list_workspace_projects/2`, the input is treated as the subtree
  root: only its descendants are returned, not the absolute root of the
  workspace.
  """
  @spec list_descendants(Ecto.UUID.t()) :: [Project.t()]
  def list_descendants(project_id) when is_binary(project_id) do
    from(p in Project,
      where: p.id in subquery(descendants_query([project_id])),
      order_by: [asc: p.name]
    )
    |> Repo.all()
  end

  @doc """
  The ids of the projects the caller may list: a repo connection's own project,
  every project to an operator, and otherwise those the caller is a member of,
  plus, to a support user, every project that allows support access, sandboxes
  included, as `Lightning.Scope` lets them open each. A superuser is a member
  like anyone else here. Every list across projects (projects, memberships,
  workflows, jobs, runs, work orders, log lines) reads this one rule. For use
  in a `subquery/1`.
  """
  @spec visible_project_ids(Scope.t()) :: Ecto.Query.t()
  def visible_project_ids(%Scope{actor: %ProjectRepoConnection{project_id: id}}),
    do: from(p in Project, where: p.id == ^id, select: p.id)

  def visible_project_ids(%Scope{instance_role: :operator}),
    do: from(p in Project, select: p.id)

  def visible_project_ids(%Scope{support_user?: true, actor: %User{} = user}),
    do:
      from(p in Project, where: p.allow_support_access, select: p.id)
      |> union(^member_project_ids_query(user))

  def visible_project_ids(%Scope{actor: %User{} = user}),
    do: member_project_ids_query(user)

  defp member_project_ids_query(%User{id: user_id}),
    do:
      from(pu in ProjectUser,
        where: pu.user_id == ^user_id,
        select: pu.project_id
      )

  @doc """
  A page of the live, top-level projects the caller may list
  (`visible_project_ids/1`), by name.

  `include` names what to load on the projects of the page the caller may
  open: `:workflows`, their live workflows by name, and `:members`, their
  `project_users` with their users, by email. A project the caller may not
  open, by the rule `:access_project` decides (today, one whose MFA requirement
  they haven't met), is listed but keeps them not loaded. Any include costs one
  query for that rule, and each one query more, whatever the page size.
  """
  @spec paginate_projects_for(Scope.t(), keyword(), [:workflows | :members]) ::
          Scrivener.Page.t()
  def paginate_projects_for(%Scope{} = scope, page, include \\ []) do
    page =
      scope
      |> visible_project_ids()
      |> live_top_level()
      |> Repo.paginate(page)

    %{page | entries: preload_accessible(scope, page.entries, include)}
  end

  defp preload_accessible(_scope, projects, []), do: projects

  defp preload_accessible(scope, projects, include) do
    loaded =
      scope
      |> accessible(projects)
      |> Repo.preload(Enum.map(include, &project_preload/1))
      |> Map.new(&{&1.id, &1})

    Enum.map(projects, &Map.get(loaded, &1.id, &1))
  end

  defp accessible(scope, projects) do
    scopes = Scope.fetch_all(scope, Enum.map(projects, & &1.id))

    Enum.filter(projects, &may_access?(scopes[&1.id]))
  end

  defp may_access?(nil), do: false

  defp may_access?(project_scope),
    do:
      Permissions.permit(
        :project_users,
        :access_project,
        project_scope,
        project_scope.project
      ) == :ok

  defp project_preload(:workflows),
    do: {:workflows, from(w in Workflow, order_by: [w.name, w.id])}

  defp project_preload(:members) do
    {:project_users,
     from(pu in ProjectUser,
       join: u in assoc(pu, :user),
       order_by: [u.email, u.id],
       preload: [user: u]
     )}
  end

  @doc """
  A page of the caller's memberships, one in each project
  `paginate_projects_for/3` lists, by project name.

  Each entry is `{membership, project_scope}`. The membership is the caller's
  `%ProjectUser{}` row, or, in a project a support user reaches through support
  access alone, a map with the `ProjectUser` fields the API sends: `role:
  :support`, and the project's id as its `id`, since there is no row. A row wins
  over support access, as it does in the policy.

  `project_scope` is the caller's `%Scope{}` in that project, for asking the
  project's policy what the membership allows. The scopes are read in one
  query, whatever the page size.
  """
  @spec paginate_memberships_for(Scope.t(), keyword()) :: Scrivener.Page.t()
  def paginate_memberships_for(%Scope{actor: %User{id: user_id}} = scope, page) do
    page =
      from(p in live_top_level(visible_project_ids(scope)),
        left_join: pu in ProjectUser,
        on: pu.project_id == p.id and pu.user_id == ^user_id,
        select: {p.id, pu}
      )
      |> Repo.paginate(page)

    scopes = Scope.fetch_all(scope, Enum.map(page.entries, &elem(&1, 0)))

    %{
      page
      | entries:
          Enum.map(page.entries, fn {project_id, project_user} ->
            {project_user || support_membership(project_id, user_id),
             scopes[project_id]}
          end)
    }
  end

  defp support_membership(project_id, user_id),
    do: %{
      id: project_id,
      project_id: project_id,
      user_id: user_id,
      role: :support
    }

  defp live_top_level(project_ids) do
    from(p in Project,
      where:
        p.id in subquery(project_ids) and
          is_nil(p.scheduled_deletion) and
          is_nil(p.parent_id),
      order_by: [p.name, p.id]
    )
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking project changes.

  ## Examples

      iex> change_project(project)
      %Ecto.Changeset{data: %Project{}}

  """
  def change_project(%Project{} = project, attrs \\ %{}) do
    Project.changeset(project, attrs)
  end

  @spec list_project_credentials(project :: Project.t()) :: [
          ProjectCredential.t()
        ]
  def list_project_credentials(%Project{} = project) do
    Ecto.assoc(project, :project_credentials)
    |> preload(credential: [:user, :oauth_client])
    |> Repo.all()
  end

  @doc """
  Fetches projects for a given user from the database.

  ## Parameters
  - user: The user struct for which projects are being queried.
  - opts: Keyword list of options including :include for associations to preload and :order_by for sorting.

  ## Returns
  - A list of projects associated with the user.
  """
  @spec get_projects_for_user(user :: User.t()) :: [Project.t()]
  def get_projects_for_user(%User{support_user: true} = user) do
    from(p in Project,
      where:
        p.allow_support_access and
          is_nil(p.scheduled_deletion) and
          is_nil(p.parent_id)
    )
    |> union(^live_top_level(member_project_ids_query(user)))
    |> Repo.all()
    |> Enum.uniq_by(& &1.id)
  end

  def get_projects_for_user(%User{} = user) do
    user
    |> member_project_ids_query()
    |> live_top_level()
    |> Repo.all()
  end

  @doc """
  Returns the user-visible project tree as a list of `ProjectTreeItem`s
  ready for a hierarchical render (walk by grouping on `parent_id`).

  The user's *access roots* are the topmost projects they can reach: every
  project they hold a `project_users` row on (any depth), plus, for support
  users, every workspace root flagged `allow_support_access`. A membership
  on a deep sandbox without membership on its ancestors is therefore a
  legitimate access root.

  Descendants are filtered by the same per-project rule: each descendant
  is included only when the user has a `project_users` row on it or is a
  support user and that descendant carries `allow_support_access: true`.
  Authority does not cascade from a parent project to its descendants.

  `parent_id` on the returned items is the *visible* parent: `nil` at each
  access root, and the nearest visible ancestor for descendants whose real
  parent is hidden. The result is not a list of persistable records; see
  `ProjectTreeItem`.
  """
  @spec get_project_tree_for_user(User.t()) :: [ProjectTreeItem.t()]
  def get_project_tree_for_user(%User{} = user) do
    case roots_for_user_tree(user) do
      [] ->
        []

      roots ->
        descendants = load_active_descendants(roots, user)
        visible = filter_descendants_for_user(descendants, user)
        shape_for_picker(roots, visible, descendants)
    end
  end

  defp load_active_descendants(roots, %User{} = user) do
    root_ids = Enum.map(roots, & &1.id)

    case Repo.all(active_descendants_query(root_ids)) do
      [] ->
        []

      desc_ids ->
        pu_for_user = project_users_for_user_query(user)

        from(p in Project,
          where: p.id in ^desc_ids,
          preload: [project_users: ^pu_for_user],
          order_by: [asc: p.name]
        )
        |> Repo.all()
    end
  end

  defp shape_for_picker(roots, visible_descendants, all_descendants) do
    Enum.map(roots, &as_access_root_item/1) ++
      descendant_tree_items(visible_descendants, roots, all_descendants)
  end

  defp project_users_for_user_query(%User{id: user_id}) do
    from(pu in ProjectUser, where: pu.user_id == ^user_id)
  end

  defp as_access_root_item(%Project{} = project) do
    %ProjectTreeItem{
      id: project.id,
      name: project.name,
      color: project.color,
      parent_id: nil,
      sandbox?: not is_nil(project.parent_id)
    }
  end

  defp descendant_tree_items(visible_descendants, roots, all_descendants) do
    project_map = Map.new(roots ++ all_descendants, &{&1.id, &1})

    visible_id_set =
      roots
      |> Enum.concat(visible_descendants)
      |> MapSet.new(& &1.id)

    Enum.map(visible_descendants, fn p ->
      %ProjectTreeItem{
        id: p.id,
        name: p.name,
        color: p.color,
        parent_id:
          nearest_visible_ancestor_id(p.parent_id, project_map, visible_id_set),
        sandbox?: true
      }
    end)
  end

  defp nearest_visible_ancestor_id(parent_id, project_map, visible_ids) do
    if MapSet.member?(visible_ids, parent_id) do
      parent_id
    else
      # Parent chain is fully in project_map by the active-descendants CTE; fetch! fails loud if that ever breaks.
      parent = Map.fetch!(project_map, parent_id)
      nearest_visible_ancestor_id(parent.parent_id, project_map, visible_ids)
    end
  end

  defp active_descendants_query(root_ids) do
    max_depth = max_project_tree_depth()

    direct_children =
      from(p in Project,
        where: p.parent_id in ^root_ids and is_nil(p.scheduled_deletion),
        select: %{id: p.id, depth: 0}
      )

    next_level_down =
      from(p in Project,
        join: d in "active_project_descendants",
        on: p.parent_id == d.id,
        where: d.depth < ^max_depth and is_nil(p.scheduled_deletion),
        select: %{id: p.id, depth: d.depth + 1}
      )

    "active_project_descendants"
    |> recursive_ctes(true)
    |> with_cte("active_project_descendants",
      as: ^union_all(direct_children, ^next_level_down)
    )
    |> select([d], type(d.id, Ecto.UUID))
  end

  defp roots_for_user_tree(%User{} = user) do
    candidates = load_candidate_roots(user)
    candidate_id_set = MapSet.new(candidates, & &1.id)
    ancestors_by_candidate = ancestor_ids_by_starting_id(candidate_id_set)

    Enum.reject(
      candidates,
      &shadowed_by_candidate_ancestor?(
        &1,
        ancestors_by_candidate,
        candidate_id_set
      )
    )
  end

  defp load_candidate_roots(%User{} = user) do
    pu_for_user = project_users_for_user_query(user)

    user
    |> candidate_roots_query()
    |> Repo.all()
    |> Repo.preload(project_users: pu_for_user)
    |> Enum.sort_by(& &1.name)
  end

  defp shadowed_by_candidate_ancestor?(
         %Project{id: id},
         ancestors_by_candidate,
         candidate_id_set
       ) do
    ancestors = Map.get(ancestors_by_candidate, id, MapSet.new())
    not MapSet.disjoint?(ancestors, candidate_id_set)
  end

  defp candidate_roots_query(%User{support_user: true} = user) do
    support_roots =
      from(p in Project,
        where:
          p.allow_support_access and
            is_nil(p.scheduled_deletion) and
            is_nil(p.parent_id)
      )

    membership_projects =
      from(p in Project,
        join: pu in assoc(p, :project_users),
        where: pu.user_id == ^user.id and is_nil(p.scheduled_deletion)
      )

    support_roots |> union(^membership_projects)
  end

  defp candidate_roots_query(%User{} = user) do
    from(p in Project,
      join: pu in assoc(p, :project_users),
      where: pu.user_id == ^user.id and is_nil(p.scheduled_deletion)
    )
  end

  defp ancestor_ids_by_starting_id(starting_ids) do
    if MapSet.size(starting_ids) == 0 do
      %{}
    else
      starting_ids
      |> MapSet.to_list()
      |> ancestor_pairs_query()
      |> Repo.all()
      |> group_ancestors_by_starting_id()
    end
  end

  defp ancestor_pairs_query(starting_ids) do
    max_depth = max_project_tree_depth()

    starting_rows =
      from(p in Project,
        where: p.id in ^starting_ids,
        select: %{starting_id: p.id, ancestor_id: p.parent_id, depth: 0}
      )

    next_ancestor_up =
      from(p in Project,
        join: a in "ancestor_walk",
        on: a.ancestor_id == p.id,
        where: not is_nil(a.ancestor_id) and a.depth < ^max_depth,
        select: %{
          starting_id: a.starting_id,
          ancestor_id: p.parent_id,
          depth: a.depth + 1
        }
      )

    "ancestor_walk"
    |> recursive_ctes(true)
    |> with_cte("ancestor_walk",
      as: ^union_all(starting_rows, ^next_ancestor_up)
    )
    |> where([a], not is_nil(a.ancestor_id))
    |> select(
      [a],
      {type(a.starting_id, Ecto.UUID), type(a.ancestor_id, Ecto.UUID)}
    )
  end

  defp group_ancestors_by_starting_id(pairs) do
    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, ancestors} -> {id, MapSet.new(ancestors)} end)
  end

  @doc """
  Returns the subset of `sandboxes` that `user` is allowed to see.

  A sandbox is visible when the user has a `project_users` row on that
  sandbox, or is a support user on a sandbox flagged
  `allow_support_access`. Visibility does not cascade from a parent
  project; each sandbox is an independent project with its own
  membership list (seeded from the parent at provision time).

  Assumes each `sandbox.project_users` is preloaded; raises
  `ArgumentError` otherwise.
  """
  @spec visible_sandboxes([Project.t()], User.t()) :: [Project.t()]
  def visible_sandboxes(sandboxes, %User{} = user) do
    Enum.each(sandboxes, &assert_project_users_loaded!(&1, "sandbox"))
    Enum.filter(sandboxes, &accessible?(&1, user))
  end

  defp assert_project_users_loaded!(
         %Project{project_users: %Ecto.Association.NotLoaded{}},
         label
       ) do
    raise ArgumentError,
          "visible_sandboxes/2 requires :project_users to be preloaded on " <>
            "the #{label}; see the function docstring"
  end

  defp assert_project_users_loaded!(%Project{}, _label), do: :ok

  @doc "Topmost ancestor of `project` that `user` can see; falls back to `project`."
  @spec access_root_for_user(Project.t(), User.t()) :: Project.t()
  def access_root_for_user(%Project{parent_id: nil} = project, %User{}),
    do: project

  def access_root_for_user(%Project{} = project, %User{} = user) do
    project.id
    |> ancestor_chain_with_user_membership(user.id)
    |> Enum.find(project, &accessible?(&1, user))
  end

  defp ancestor_chain_with_user_membership(project_id, user_id) do
    max_depth = max_project_tree_depth()

    seed =
      from(p in Project,
        where: p.id == ^project_id,
        select: %{id: p.id, depth: 0}
      )

    step_up =
      from(p in Project,
        join: walked in "ancestor_walk",
        on: walked.id == p.id,
        where: walked.depth < ^max_depth and not is_nil(p.parent_id),
        select: %{id: p.parent_id, depth: walked.depth + 1}
      )

    from(p in Project,
      join: a in "ancestor_walk",
      on: a.id == p.id,
      left_join: pu in ProjectUser,
      on: pu.project_id == p.id and pu.user_id == ^user_id,
      order_by: [desc: a.depth],
      preload: [project_users: pu]
    )
    |> with_cte("ancestor_walk", as: ^union_all(seed, ^step_up))
    |> recursive_ctes(true)
    |> Repo.all()
  end

  @doc "Display name from `access_root` down to `project`, joined by `/`."
  @spec display_name_within_access_root(Project.t(), Project.t()) :: String.t()
  def display_name_within_access_root(
        %Project{} = project,
        %Project{id: access_root_id}
      ) do
    project
    |> preload_ancestors()
    |> truncate_parent_chain(access_root_id)
    |> Project.display_name()
  end

  defp truncate_parent_chain(%Project{id: id} = project, id),
    do: %{project | parent: nil}

  defp truncate_parent_chain(
         %Project{parent: %Project{} = parent} = project,
         access_root_id
       ),
       do: %{project | parent: truncate_parent_chain(parent, access_root_id)}

  defp truncate_parent_chain(%Project{} = project, _access_root_id),
    do: project

  defp accessible?(%Project{} = project, %User{} = user) do
    member?(project, user) or support_access?(project, user)
  end

  defp support_access?(
         %Project{allow_support_access: true},
         %User{support_user: true}
       ),
       do: true

  defp support_access?(_project, _user), do: false

  defp member?(%Project{project_users: pus}, %User{id: user_id}) do
    Enum.any?(pus, &(&1.user_id == user_id))
  end

  defp filter_descendants_for_user(descendants, %User{} = user) do
    Enum.filter(descendants, &accessible?(&1, user))
  end

  defp project_user_role_query(%User{id: user_id}, %Project{id: project_id}) do
    from(p in Project,
      join: pu in assoc(p, :project_users),
      where: p.id == ^project_id and pu.user_id == ^user_id,
      select: pu.role
    )
  end

  @doc """
  Returns the role of a user in a project.
  Possible roles are :admin, :viewer, :editor, and :owner

  ## Examples

      iex> get_project_user_role(user, project)
      :admin

      iex> get_project_user_role(user, project)
      :viewer

      iex> get_project_user_role(user, project)
      :editor

      iex> get_project_user_role(user, project)
      :owner

  """
  @spec get_project_user_role(user :: User.t(), project :: Project.t()) ::
          atom() | nil
  def get_project_user_role(user, project) do
    project_user_role_query(user, project)
    |> Repo.one()
  end

  @spec select_first_project_for_user(user :: User.t()) :: Project.t() | nil
  def select_first_project_for_user(user) do
    from(p in Project,
      join: pu in assoc(p, :project_users),
      where: pu.user_id == ^user.id and is_nil(p.scheduled_deletion),
      limit: 1
    )
    |> Repo.one()
  end

  def get_project_credential(project_id, credential_id) do
    from(pc in ProjectCredential,
      where:
        pc.credential_id == ^credential_id and
          pc.project_id == ^project_id
    )
    |> Repo.one()
  end

  @doc """
  Exports a project as yaml.

  The `format` is required and selects the serializer:
    * `:v1` — legacy Lightning format (`Lightning.ExportUtils`). Hard-wired
      for the provisioner API so external CLIs that consume
      `GET /api/provision/yaml` keep working.
    * `:v2` — portability spec format (`Lightning.Workflows.YamlFormat.V2`).
      Used by the in-app "Export project as YAML" download.

  `snapshot_ids` may be `nil` (export current workflows) or a list of
  snapshot ids (export those specific snapshots).

  ## Examples

      iex> export_project(:yaml, project_id, nil, :v2)
      {:ok, string}

  Returns `{:error, message}` when two entities in the project would be written
  under the same key in the spec. See
  `Lightning.ExportUtils.DuplicateKeyError`.

  """
  @spec export_project(:yaml, Ecto.UUID.t(), [Ecto.UUID.t()] | nil, :v1 | :v2) ::
          {:ok, binary} | {:error, binary}
  def export_project(:yaml, project_id, snapshot_ids, format)
      when format in [:v1, :v2] do
    project = get_project!(project_id)

    snapshots =
      if snapshot_ids,
        do: Snapshot.get_all_by_ids(snapshot_ids, project_id),
        else: nil

    case format do
      :v1 -> ExportUtils.generate_new_yaml(project, snapshots)
      :v2 -> V2.serialize_project(project, snapshots)
    end
  end

  @doc """
  Given a project, this function sets a scheduled deletion
  date based on the PURGE_DELETED_AFTER_DAYS environment variable. If no ENV is
  set, this date defaults to NOW but the automatic project purge cronjob will
  never run. (Note that subsequent logins will be blocked for projects pending
  deletion.)
  """
  def schedule_project_deletion(project) do
    Multi.new()
    |> scheduled_project_deletion_changes(project: project)
    |> Repo.transaction()
    |> case do
      {:ok, %{project: updated_project}} ->
        Events.project_deletion_scheduled(updated_project.id)

        {:ok, updated_project}

      {:error, _op, changeset, _changes} ->
        {:error, changeset}
    end
  end

  def scheduled_project_deletion_changes(multi, [{project_op, project}]) do
    date =
      case Lightning.Config.purge_deleted_after_days() do
        nil -> DateTime.utc_now()
        integer -> DateTime.utc_now() |> Timex.shift(days: integer)
      end

    multi
    |> Multi.merge(fn _changes ->
      triggers = project_triggers_query(project) |> Repo.all()

      Enum.reduce(triggers, Multi.new(), fn trigger, multi ->
        Multi.update(
          multi,
          "update_trigger#{trigger.id}",
          Trigger.changeset(trigger, %{"enabled" => false})
        )
      end)
    end)
    |> Multi.update(
      project_op,
      Ecto.Changeset.change(project, %{
        scheduled_deletion: DateTime.truncate(date, :second)
      })
    )
    |> Multi.run("notify_users#{project.id}", fn _repo, _changes ->
      :ok =
        Ecto.assoc(project, :users)
        |> Repo.all()
        |> Enum.each(fn user ->
          UserNotifier.notify_project_deletion(
            user,
            project
          )
        end)

      {:ok, nil}
    end)
  end

  @doc """
  Deletes project work orders in batches
  """
  @spec delete_project_workorders(Project.t(), non_neg_integer()) :: :ok
  def delete_project_workorders(project, batch_size \\ 1000) do
    :ok =
      project
      |> project_workorders_query()
      |> delete_workorders_history(batch_size)
  end

  @doc """
  Deletes project dataclips in batches
  """
  @spec delete_project_dataclips(Project.t(), non_neg_integer()) :: :ok
  def delete_project_dataclips(project, batch_size \\ 1000) do
    project
    |> project_dataclips_query()
    |> delete_dataclips(batch_size)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the project scheduled_deletion.

  ## Examples

      iex> validate_for_deletion(project)
      %Ecto.Changeset{data: %Project{}}

  """
  def validate_for_deletion(project, attrs) do
    Project.deletion_changeset(project, attrs)
  end

  def cancel_scheduled_deletion(project_id) do
    get_project!(project_id)
    |> Ecto.Changeset.change(%{scheduled_deletion: nil})
    |> Repo.update()
  end

  defp wipe_dataclips_for(%Project{dataclip_retention_period: period} = project)
       when is_integer(period) do
    batch_size = Config.activity_cleanup_chunk_size()
    # Wiping only sets a column, it doesn't remove the row from the index like
    # a delete would - so a small per-update batch re-walks a growing prefix
    # of already-wiped rows on every iteration. Fetch a much larger slice of
    # ids up front to amortise that walk, then apply the actual updates in
    # batch_size-sized chunks by primary key.
    fetch_size = batch_size * 100

    eligible_query =
      from d in Dataclip,
        where: d.project_id == ^project.id,
        where: d.inserted_at < ago(^period, "day"),
        where: d.type in [:http_request, :step_result, :saved_input, :kafka],
        where: is_nil(d.name),
        where: is_nil(d.wiped_at),
        # Matches dataclips_pending_wipe_idx's sort column, so this is
        # satisfied by the index scan itself - no extra Sort node, and each
        # page still stops after fetch_size instead of scanning every
        # eligible row to find an arbitrary top-N.
        order_by: [asc: d.inserted_at],
        select: d.id

    Stream.repeatedly(fn ->
      ids =
        eligible_query
        |> limit(^fetch_size)
        |> Repo.all(timeout: Config.default_ecto_database_timeout() * 10)

      if ids == [], do: nil, else: ids
    end)
    |> Stream.take_while(& &1)
    |> Enum.reduce(0, fn ids, acc ->
      wiped =
        ids
        |> Enum.chunk_every(batch_size)
        |> Enum.reduce(0, fn chunk, chunk_acc ->
          {count, _} =
            from(d in Dataclip, where: d.id in ^chunk)
            |> Lightning.Invocation.Query.wipe_dataclips()
            |> Repo.update_all([],
              timeout: Config.default_ecto_database_timeout() * 10
            )

          chunk_acc + count
        end)

      acc + wiped
    end)
    |> then(&{:ok, &1})
  end

  defp wipe_dataclips_for(_project) do
    {:error, :missing_dataclip_retention_period}
  end

  @doc """
  Removes every stored file belonging to a project, both the object in the
  storage backend and the `project_files` row.

  Used by the deletion path: `project_files.project_id` doesn't cascade, so
  these have to go before the project itself can be deleted. Returns the files
  that could not be removed, so the caller can stop rather than tear the
  project down around an archive that is still sitting in storage.
  """
  @spec remove_all_files_for(Project.t()) :: :ok | {:error, [Projects.File.t()]}
  def remove_all_files_for(%Project{id: project_id}) do
    from(f in Projects.File, where: f.project_id == ^project_id)
    |> Repo.all()
    |> Enum.reject(&remove_file/1)
    |> case do
      [] -> :ok
      remaining -> {:error, remaining}
    end
  end

  defp remove_expired_files_for(%Project{
         id: project_id,
         history_retention_period: period
       }) do
    if not is_nil(period) do
      from(f in Projects.File,
        where:
          f.project_id == ^project_id and f.inserted_at < ago(^period, "day")
      )
      |> Repo.all()
      |> Enum.each(&remove_file/1)
    end

    :ok
  end

  # Returns true when the file is gone, both from storage and from the table.
  defp remove_file(%Projects.File{} = project_file) do
    if is_nil(project_file.path) do
      Logger.warning(
        "Deleting orphaned project file #{project_file.id} " <>
          "for project #{project_file.project_id} " <>
          "with nil path (likely a failed export)"
      )
    end

    with :ok <- ProjectFileDefinition.delete(project_file),
         {:ok, _} <- Repo.delete(project_file) do
      true
    else
      {:error, reason} ->
        Logger.error(
          "Failed to delete stored file #{project_file.path} for project " <>
            "#{project_file.project_id}: #{inspect(reason)}"
        )

        false
    end
  end

  defp delete_history_for(
         %Project{
           history_retention_period: period_days
         } = project
       )
       when is_integer(period_days) do
    :ok =
      project
      |> project_workorders_query()
      |> delete_workorders_history(
        Config.activity_cleanup_chunk_size(),
        period_days
      )

    dataclips_query =
      from d in Dataclip,
        as: :dataclip,
        where: d.project_id == ^project.id,
        where: d.inserted_at < ago(^period_days, "day"),
        left_join: wo in WorkOrder,
        on: d.id == wo.dataclip_id,
        left_join: r in Run,
        on: d.id == r.dataclip_id,
        left_join: s in Step,
        on: d.id == s.input_dataclip_id or d.id == s.output_dataclip_id,
        where:
          is_nil(d.name) and is_nil(wo.id) and is_nil(r.id) and is_nil(s.id),
        select: d.id

    delete_dataclips(
      dataclips_query,
      Config.activity_cleanup_chunk_size()
    )

    :ok
  end

  defp delete_history_for(_project) do
    {:error, :missing_history_retention_period}
  end

  defp delete_channel_history_for(%Project{
         id: project_id,
         history_retention_period: period_days
       })
       when is_integer(period_days) do
    Lightning.Channels.delete_expired_requests(project_id, period_days)
  end

  defp delete_channel_history_for(_project), do: :ok

  defp delete_workorders_history(
         project_workorders_query,
         batch_size,
         retention_period_days \\ nil
       ) do
    workorders_query =
      if retention_period_days do
        where(
          project_workorders_query,
          [wo],
          wo.last_activity < ago(^retention_period_days, "day")
        )
      else
        project_workorders_query
      end

    delete_workorders_in_batches(workorders_query, batch_size)

    # If it's on a retention cleanup, it also deletes unused snapshots after the workorders deletion.
    # Otherwise, it's a cleanup for the whole project when the snapshots are automatically deleted
    # by the workflows deletion.
    if retention_period_days,
      do: delete_unused_snapshots(project_workorders_query),
      else: :ok
  end

  defp delete_workorders_in_batches(workorders_query, batch_size) do
    timeout = Config.default_ecto_database_timeout() * 3

    delete_until_empty(fn ->
      {:ok, deleted} =
        Repo.transaction(
          fn ->
            ids =
              workorders_query
              |> select([wo], wo.id)
              |> limit(^batch_size)
              |> Repo.all(timeout: timeout)

            {_count, _} =
              Repo.delete_all(
                from(s in Step,
                  join: r in assoc(s, :runs),
                  where: r.work_order_id in ^ids
                ),
                returning: false,
                timeout: timeout
              )

            {count, _} =
              Repo.delete_all(from(wo in WorkOrder, where: wo.id in ^ids),
                returning: false,
                timeout: timeout
              )

            count
          end,
          timeout: timeout * 2
        )

      deleted
    end)
  end

  defp delete_unused_snapshots(workorders_query) do
    batch_size = 100

    unused_snapshots_query =
      Lightning.Workflows.Query.unused_snapshots()
      |> join(:inner, [ws], w in assoc(ws, :workflow))
      |> join(:inner, [ws, w], wo in subquery(workorders_query),
        on: wo.workflow_id == w.id
      )

    delete_until_empty(fn ->
      unused_ids = unused_snapshots_query |> limit(^batch_size) |> Repo.all()

      {count, _} =
        from(s in Snapshot, where: s.id in ^unused_ids)
        |> Repo.delete_all(returning: false)

      count
    end)
  end

  defp delete_dataclips(dataclips_query, batch_size) do
    dataclips_delete_query =
      Dataclip
      |> with_cte("dataclips_to_delete",
        as: ^limit(dataclips_query, ^batch_size)
      )
      |> join(:inner, [d], dtd in "dataclips_to_delete", on: d.id == dtd.id)

    delete_until_empty(fn ->
      {count, _dataclips} =
        Repo.delete_all(dataclips_delete_query,
          returning: false,
          timeout: Config.default_ecto_database_timeout() * 10
        )

      count
    end)
  end

  defp delete_until_empty(delete_batch) do
    if delete_batch.() > 0, do: delete_until_empty(delete_batch), else: :ok
  end

  @doc """
  Creates an account for one person and adds them to `project` with `role`,
  emailing them a link to set their password, as `invite_collaborators/3`
  does for a list. `attrs` holds `:email`, `:first_name`, `:last_name` and
  `:role`.

  Returns the new membership with its user loaded, or
  `{:error, :user_registration_failed}` when the account can't be created,
  such as for an email already taken.
  """
  @spec invite_project_member(Project.t(), map(), Lightning.Actor.t()) ::
          {:ok, ProjectUser.t()} | {:error, term()}
  def invite_project_member(%Project{} = project, attrs, inviter) do
    with {:ok, changes} <- invite_collaborators(project, [attrs], inviter) do
      user = changes[{:new_user, attrs.email}]
      get_project_member(project.id, user.id)
    end
  end

  def invite_collaborators(project, collaborators, inviter) do
    multi =
      Multi.new()
      |> Multi.put(:collaborators, collaborators)
      |> Multi.merge(&register_users/1)
      |> Multi.merge(&add_users_to_project(&1, project, collaborators, inviter))
      |> Multi.run(:send_invitations, fn _repo, changes ->
        send_invitations(changes, project, inviter)
      end)

    with {:ok, %{project: project, membership_changes: changes}} = result <-
           execute_transaction(multi) do
      broadcast_membership_changes(project.id, changes)
      result
    end
  end

  defp execute_transaction(%Ecto.Multi{} = multi) do
    case Repo.transaction(multi) do
      {:ok, changes} -> {:ok, changes}
      {:error, _op, changeset, _changes} -> {:error, changeset}
    end
  end

  defp add_users_to_project(changes, project, collaborators, inviter) do
    {project, params} =
      membership_params(
        project,
        build_project_users_list(collaborators, changes)
      )

    membership_multi(
      project,
      Project.project_with_users_changeset(project, params),
      inviter
    )
  end

  defp register_users(%{collaborators: collaborators}) do
    Enum.reduce(collaborators, Multi.new(), fn collaborator, multi ->
      user_params =
        collaborator
        |> Map.take([:first_name, :last_name, :email])
        |> Map.put(:password, generate_random_password())

      Multi.run(
        multi,
        {:new_user, collaborator.email},
        fn _repo, _changes ->
          with {:error, _reason} <- AccountHook.handle_register_user(user_params) do
            {:error, :user_registration_failed}
          end
        end
      )
    end)
  end

  defp generate_random_password do
    :crypto.strong_rand_bytes(12)
    |> Base.encode64(padding: false)
  end

  defp build_project_users_list(collaborators, changes) do
    Enum.map(collaborators, fn collaborator ->
      user = changes[{:new_user, collaborator.email}]
      %{role: collaborator.role, user_id: user.id}
    end)
  end

  defp send_invitations(changes, project, inviter) do
    case generate_user_tokens(changes) do
      {:ok, tokens} ->
        Enum.each(tokens, fn {:encoded_token, email, encoded_token} ->
          user = find_user_by_email(changes, email)
          role = find_role_by_email(changes, email)

          UserNotifier.deliver_project_invitation_email(
            user,
            inviter,
            project,
            role,
            encoded_token
          )
        end)

        {:ok, :invitations_sent}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp generate_user_tokens(changes) do
    Enum.reduce_while(changes, {:ok, []}, fn
      {{:new_user, email}, user}, {:ok, acc} ->
        {encoded_token, user_token} =
          UserToken.build_email_token(user, "reset_password", user.email)

        case Repo.insert(user_token) do
          {:ok, _} ->
            {:cont, {:ok, [{:encoded_token, email, encoded_token} | acc]}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end

      _, acc ->
        {:cont, acc}
    end)
  end

  defp find_user_by_email(changes, email) do
    Enum.find_value(changes, fn {key, val} ->
      if key == {:new_user, email}, do: val
    end)
  end

  defp find_role_by_email(changes, email) do
    Enum.find_value(changes[:collaborators], fn collaborator ->
      if collaborator.email == email, do: collaborator.role
    end)
  end

  def list_project_files(%Project{id: project_id}, opts \\ []) do
    sort_order = Keyword.get(opts, :sort, :desc)

    from(pf in Projects.File,
      where: pf.project_id == ^project_id,
      order_by: [{^sort_order, pf.inserted_at}],
      preload: [:created_by]
    )
    |> Repo.all()
  end

  @doc """
  Returns the *direct* sandboxes (children) of a parent project, ordered by `name` (ASC).

  This is a flat view: only rows where `parent.id == child.parent_id` are returned.
  If we later support arbitrarily deep nesting, switch this to a recursive CTE.

  Intentionally **unfiltered** by `scheduled_deletion`. This function is the
  recursive walker used by `Lightning.Extensions.ProjectHook.handle_delete_project/1`
  to cascade hard-deletes through the subtree at purge time. Filtering would
  skip scheduled descendants and (because the parent FK is `:nilify_all`) leave
  them as orphan root projects in the database. User-facing surfaces should
  use `list_workspace_projects/2`, which returns the full workspace and lets
  the caller decide what to display: the sandboxes list shows scheduled rows
  in a separate "Recently Deleted" section, while the picker filters them out
  at the SQL level in `get_project_tree_for_user/1`'s active-descendants CTE.
  """
  @spec list_sandboxes(Ecto.UUID.t()) :: [Project.t()]
  def list_sandboxes(parent_id) when is_binary(parent_id) do
    from(p in Project,
      where: p.parent_id == ^parent_id,
      order_by: p.name,
      preload: :parent
    )
    |> Repo.all()
  end

  @doc """
  Lists a parent project's active sandboxes for the "Edit in sandbox" picker.

  Returns only the direct children of `parent_id` that are not scheduled for
  deletion, sorted by `inserted_at` descending to match the "Created {relative}"
  label the picker renders for each sandbox. Each sandbox preloads only its
  owner `project_user` (and their user) for owner display, and resolves the
  clone of the workflow named `workflow_name` so the caller can offer a direct
  "join" target. The resolved workflow id is returned as `:joinable_workflow_id`,
  or `nil` when the sandbox has no workflow with that name.
  """
  @spec list_active_sandboxes_for_editing(Ecto.UUID.t(), String.t()) :: [
          {Project.t(), Ecto.UUID.t() | nil}
        ]
  def list_active_sandboxes_for_editing(parent_id, workflow_name)
      when is_binary(parent_id) and is_binary(workflow_name) do
    owner_preload =
      from(pu in ProjectUser, where: pu.role == :owner, preload: :user)

    sandboxes =
      from(p in Project,
        where: p.parent_id == ^parent_id and is_nil(p.scheduled_deletion),
        order_by: [desc: p.inserted_at],
        preload: [project_users: ^owner_preload]
      )
      |> Repo.all()

    joinable_workflow_ids = joinable_workflow_ids(sandboxes, workflow_name)

    Enum.map(sandboxes, fn sandbox ->
      {sandbox, Map.get(joinable_workflow_ids, sandbox.id)}
    end)
  end

  defp joinable_workflow_ids([], _workflow_name), do: %{}

  defp joinable_workflow_ids(sandboxes, workflow_name) do
    sandbox_ids = Enum.map(sandboxes, & &1.id)

    from(w in Workflow,
      where:
        w.project_id in ^sandbox_ids and w.name == ^workflow_name and
          is_nil(w.deleted_at),
      select: {w.project_id, w.id}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Checks if a sandbox with the given name exists under the parent project.

  Returns `true` if a sandbox exists, `false` otherwise.
  Optionally excludes a specific sandbox by ID (useful for edit operations).
  """
  def sandbox_name_exists?(parent_id, name, excluding_id \\ nil)
      when is_binary(parent_id) and is_binary(name) do
    query =
      from(p in Project,
        where: p.parent_id == ^parent_id and p.name == ^name,
        select: p.id
      )

    query =
      if excluding_id do
        from(p in query, where: p.id != ^excluding_id)
      else
        query
      end

    Repo.exists?(query)
  end

  @doc """
  Creates a sandbox under `parent` through `create_project/3`, recording
  `actor` as having created it.

  Emails no collaborators.

  ## Notes

  * Child names are scoped-unique by `(parent_id, name)`. Root names may repeat,
    but two siblings cannot share a name (enforced by the `projects_unique_child_name` index).
  * This function does **not** clone workflows, credentials, or dataclips. It only creates
    a new project row with `parent_id` set. See sandbox provisioning flow for full cloning.

  ## Returns

  * `{:ok, %Project{}}` on success
  * `{:error, %Ecto.Changeset{}}` on validation/unique errors
  """
  @spec create_sandbox(Project.t(), map(), Lightning.Actor.t()) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def create_sandbox(%Project{id: parent_id}, attrs, actor) do
    attrs
    |> Map.put(:parent_id, parent_id)
    |> create_project(actor, notify: false)
  end

  @doc """
  Returns all projects in a workspace hierarchy.

  Returns a map with the root project and all its descendant sandboxes at any depth level.
  Uses a recursive CTE to traverse the entire project tree from root to leaves.
  Descendants are sorted as a flat list according to the specified options.

  ## Options
  - `sort_by`: Field to sort by (`:name`, `:inserted_at`, `:updated_at`). Defaults to `:name`.
  - `sort_order`: Sort direction (`:asc` or `:desc`). Defaults to `:asc`.

  ## Examples
      # Default sorting (name ascending)
      Projects.list_workspace_projects(project_id)

      # Sort by name descending
      Projects.list_workspace_projects(project_id, sort_by: :name, sort_order: :desc)

      # Sort by creation date
      Projects.list_workspace_projects(project_id, sort_by: :inserted_at, sort_order: :desc)
  """
  def list_workspace_projects(project_id_or_struct, opts \\ [])

  @spec list_workspace_projects(Ecto.UUID.t(), keyword()) :: %{
          root: Project.t(),
          descendants: [Project.t()]
        }
  def list_workspace_projects(project_id, opts) when is_binary(project_id) do
    project = get_project!(project_id)
    root = root_of(project)

    sort_by = Keyword.get(opts, :sort_by, :name)
    sort_order = Keyword.get(opts, :sort_order, :asc)

    valid_sort_fields = [:name, :inserted_at, :updated_at]
    valid_sort_orders = [:asc, :desc]

    unless sort_by in valid_sort_fields do
      raise ArgumentError,
            "Invalid sort_by option: #{sort_by}. Valid options are: #{inspect(valid_sort_fields)}"
    end

    unless sort_order in valid_sort_orders do
      raise ArgumentError,
            "Invalid sort_order option: #{sort_order}. Valid options are: #{inspect(valid_sort_orders)}"
    end

    max_depth = max_project_tree_depth()

    descendants_query =
      from(p in Project,
        where: p.parent_id == ^root.id,
        select: %{id: p.id, parent_id: p.parent_id, depth: 0}
      )

    recursive_query =
      from(p in Project,
        join: d in "descendants",
        on: p.parent_id == d.id,
        where: d.depth < ^max_depth,
        select: %{id: p.id, parent_id: p.parent_id, depth: d.depth + 1}
      )

    order_by_clause =
      case {sort_order, sort_by} do
        {:asc, field} -> [asc: dynamic([p], field(p, ^field))]
        {:desc, field} -> [desc: dynamic([p], field(p, ^field))]
      end

    {[root | _rest], descendants} =
      Project
      |> with_cte("descendants", as: ^descendants_query)
      |> recursive_ctes(true)
      |> with_cte("descendants",
        as: ^union_all(descendants_query, ^recursive_query)
      )
      |> join(:left, [p], d in "descendants", on: p.id == d.id)
      |> where([p, d], p.id == ^root.id or not is_nil(d.id))
      |> order_by(^order_by_clause)
      |> preload([:parent, :project_users])
      |> Repo.all()
      |> Enum.split_with(&(&1.id == root.id))

    %{root: root, descendants: descendants}
  end

  @spec list_workspace_projects(Project.t(), keyword()) :: %{
          root: Project.t(),
          descendants: [Project.t()]
        }
  def list_workspace_projects(%Project{id: project_id}, opts) do
    list_workspace_projects(project_id, opts)
  end

  @doc """
  Creates a new sandbox project by cloning from a parent project.

  ## Parameters
  * `parent` - Project to clone from
  * `actor` - User creating the sandbox (needs `:owner` or `:admin` role on parent)
  * `attrs` - Creation attributes (name, color, env, collaborators, dataclip_ids)

  ## Returns
  * `{:ok, sandbox_project}` - Successfully created sandbox
  * `{:error, :unauthorized}` - Actor lacks permission on parent
  * `{:error, changeset}` - Validation or database error

  See `Lightning.Projects.Sandboxes.provision/3` for detailed behavior.
  """
  @spec provision_sandbox(Project.t(), User.t(), Sandboxes.provision_attrs()) ::
          {:ok, Project.t()} | {:error, term()}
  defdelegate provision_sandbox(parent, actor, attrs),
    to: Sandboxes,
    as: :provision

  @doc """
  Provisions a sandbox from `parent` and returns the sandbox together with its
  clone of `workflow_name`, so the "Edit in sandbox" flow lands the user on the
  edited workflow.

  The edited clone comes in disabled and `:draft`, exactly like every other
  cloned workflow: the clone is deliberately NOT promoted to live. Taking it
  live in the sandbox is what turns its triggers on, so a user can test
  connections against dev systems.
  """
  @spec provision_editing_sandbox(Project.t(), User.t(), String.t(), map()) ::
          {:ok,
           %{
             sandbox: Project.t(),
             workflow: Workflow.t(),
             starting_dataclip_id: Ecto.UUID.t() | nil
           }}
          | {:error, term()}
  def provision_editing_sandbox(parent, actor, workflow_name, attrs) do
    with {:ok, sandbox} <- provision_sandbox(parent, actor, attrs) do
      case Lightning.Workflows.get_workflow_by_name(sandbox.id, workflow_name) do
        %Workflow{} = workflow ->
          {:ok,
           %{
             sandbox: sandbox,
             workflow: workflow,
             starting_dataclip_id: sandbox.starting_dataclip_id
           }}

        nil ->
          Logger.error(
            "Cloned workflow #{inspect(workflow_name)} not found in " <>
              "provisioned sandbox ##{sandbox.id}; deleting the orphaned sandbox."
          )

          case delete_project(sandbox) do
            {:ok, _} ->
              :ok

            {:error, reason} ->
              Logger.warning(
                "Failed to delete orphaned sandbox ##{sandbox.id} after a " <>
                  "missing cloned workflow; it may linger and consume the " <>
                  "parent's sandbox quota: #{inspect(reason)}"
              )
          end

          {:error, :internal_error}
      end
    end
  end

  @doc """
  Promotes a workflow edited inside a sandbox back to its parent project.

  Reuses `Sandboxes.merge/4` scoped to the single workflow, so siblings on the
  parent pass through untouched. Authorization is the caller's, as it is there.
  Archiving the sandbox is separate, so several workflows can be promoted from
  one sandbox before it is retired.

  Returns `{:ok, %{parent_project_id: id, workflow_id: id | nil}}`,
  `{:error, :not_a_sandbox}`, or the merge's own error.
  """
  @spec promote_workflow(Workflow.t(), User.t()) ::
          {:ok,
           %{
             parent_project_id: Ecto.UUID.t(),
             workflow_id: Ecto.UUID.t() | nil
           }}
          | {:error, :not_a_sandbox | term()}
  def promote_workflow(%Workflow{} = sandbox_workflow, %User{} = actor) do
    sandbox = get_project(sandbox_workflow.project_id)

    case sandbox && sandbox.parent_id do
      nil ->
        {:error, :not_a_sandbox}

      parent_id ->
        parent = get_project(parent_id)

        with {:ok, _updated_parent} <-
               Sandboxes.merge(sandbox, parent, actor, %{
                 selected_workflow_ids: [sandbox_workflow.id],
                 record_release: :promote
               }) do
          parent_workflow_id =
            with %Workflow{name: name} <- Repo.reload(sandbox_workflow),
                 %Workflow{id: id} <-
                   Lightning.Workflows.get_workflow_by_name(parent.id, name) do
              id
            else
              _ -> nil
            end

          {:ok,
           %{
             parent_project_id: parent.id,
             workflow_id: parent_workflow_id
           }}
        end
    end
  end

  @doc """
  Updates a sandbox project's basic attributes (name, color, env).

  ## Parameters
  * `sandbox` - Sandbox to update (project struct or ID string)
  * `actor` - User performing update (needs `:owner` or `:admin` role on sandbox)
  * `attrs` - Map with name, color, and/or env keys

  ## Returns
  * `{:ok, updated_sandbox}` - Successfully updated
  * `{:error, :unauthorized}` - Actor lacks permission
  * `{:error, :not_found}` - Sandbox not found
  * `{:error, :audit_failed}` - The audit event was refused
  * `{:error, :concurrent_edit}` - Another request deleted the sandbox while
    this one ran
  * `{:error, changeset}` - Validation error
  """
  @spec update_sandbox(Project.t() | Ecto.UUID.t(), User.t(), map()) ::
          {:ok, Project.t()}
          | {:error,
             :unauthorized
             | :not_found
             | :audit_failed
             | :concurrent_edit
             | Ecto.Changeset.t()}
  defdelegate update_sandbox(sandbox, actor, attrs),
    to: Sandboxes,
    as: :update_sandbox

  @doc """
  Deletes a sandbox and all its descendant projects.

  **Warning**: Permanently removes the sandbox and any nested sandboxes.

  ## Parameters
  * `sandbox` - Sandbox to delete (project struct or ID string)
  * `actor` - User performing deletion (needs `:owner` or `:admin` role on sandbox)

  ## Returns
  * `{:ok, deleted_sandbox}` - Successfully deleted
  * `{:error, :unauthorized}` - Actor lacks permission
  * `{:error, :not_found}` - Sandbox not found
  """
  @spec delete_sandbox(Project.t() | Ecto.UUID.t(), User.t()) ::
          {:ok, Project.t()} | {:error, :unauthorized | :not_found | term()}
  defdelegate delete_sandbox(sandbox, actor), to: Sandboxes, as: :delete_sandbox
end
