defmodule Lightning.Projects.SandboxMerges do
  @moduledoc """
  The merges a person asks for through the API, around
  `Lightning.Projects.Sandboxes.merge/4`: merging a sandbox into a project in
  its workspace, and promoting a sandbox's changes into its parent.

  Callers authorise first. Both take a person, since a merge's audit trail and
  credential checks record a user.
  """
  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias Lightning.Projects.MergeProjects
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.VersionControl

  @doc """
  The project `id` names in `sandbox`'s workspace, other than the sandbox
  itself: `{:error, :not_found}` for any other.
  """
  @spec fetch_in_workspace(Project.t(), Ecto.UUID.t()) ::
          {:ok, Project.t()} | {:error, :not_found}
  def fetch_in_workspace(%Project{} = sandbox, id) do
    with %Project{} = target <- Projects.get_project(id),
         false <- target.id == sandbox.id,
         true <- Projects.root_of(target).id == Projects.root_of(sandbox).id do
      {:ok, target}
    else
      _other -> {:error, :not_found}
    end
  end

  @doc """
  The names of the workflows in `target` that changed since `sandbox` was
  made from it, which a merge would overwrite.
  """
  @spec diverged(Project.t(), Project.t()) :: [String.t()]
  def diverged(sandbox, target),
    do: sandbox |> MergeProjects.diverged_workflows(target) |> Enum.sort()

  @doc """
  The names of `sandbox`'s collections that `target` lacks.
  """
  @spec collections_to_create(Project.t(), Project.t()) :: [String.t()]
  def collections_to_create(sandbox, target),
    do: Sandboxes.preview_collections(sandbox, target).to_create

  @doc """
  Merges `sandbox` into `target` and schedules the sandbox for deletion.

  A GitHub-connected target is pushed to its repo before and after the merge.
  Workflows open in the editor are reset to the merged version by the merge
  itself. Options:

    * `:workflow_ids` - the sandbox workflows to bring across, or `nil` for all
    * `:credential_ids` - sandbox-only credentials to bring across
    * `:collections` - the names of the sandbox's collections to create in the
      target, or `nil` for all
  """
  @spec merge_into(Project.t(), Project.t(), User.t(), map()) ::
          {:ok, Project.t()} | {:error, term()}
  def merge_into(sandbox, target, %User{} = actor, opts) do
    skip =
      case opts[:collections] do
        nil -> []
        names -> collections_to_create(sandbox, target) -- names
      end

    push(target, "pre-merge commit")

    with {:ok, merged} <-
           Sandboxes.merge(sandbox, target, actor, %{
             selected_workflow_ids: opts[:workflow_ids],
             selected_credential_ids: opts[:credential_ids] || [],
             skip_collections: skip
           }),
         {:ok, _scheduled} <- Sandboxes.schedule_sandbox_deletion(sandbox, actor) do
      push(target, "Merged sandbox #{sandbox.name}")
      {:ok, merged}
    else
      error -> normalize(error)
    end
  end

  # A merge refused by the plan's limit is `:exceeds_limit`; anything else
  # that stopped it, already logged by `Sandboxes.merge/4`, is `:merge_failed`.
  defp normalize({:error, %Lightning.Extensions.Message{}}),
    do: {:error, :exceeds_limit}

  defp normalize({:error, _reason}), do: {:error, :merge_failed}

  defp push(project, message) do
    if VersionControl.get_repo_connection_for_project(project.id),
      do: VersionControl.push_project(project.id, message)
  end

  @doc """
  What `sandbox` changes against its parent, by workflow name: workflows it
  `added`, workflows of the parent it `removed`, and workflows it `changed`,
  and the collection names it would add.
  """
  @spec promotion_changes(Project.t()) :: map()
  def promotion_changes(%Project{} = sandbox) do
    parent = Projects.get_project!(sandbox.parent_id)
    {sandbox_workflows, parent_workflows} = workflows(sandbox, parent)
    sandbox_names = MapSet.new(sandbox_workflows, & &1.name)
    parent_names = MapSet.new(parent_workflows, & &1.name)

    %{
      parent: parent,
      added: sandbox_names |> MapSet.difference(parent_names) |> Enum.sort(),
      removed: parent_names |> MapSet.difference(sandbox_names) |> Enum.sort(),
      changed:
        parent
        |> MergeProjects.diverged_workflows(sandbox)
        |> Enum.filter(&MapSet.member?(parent_names, &1))
        |> Enum.sort(),
      collections: collections_to_create(sandbox, parent)
    }
  end

  @doc """
  Merges every change of `sandbox` into its parent as a new version, deleting
  from the parent the workflows the sandbox removed. The sandbox stays.
  """
  @spec promote(Project.t(), User.t()) :: {:ok, Project.t()} | {:error, term()}
  def promote(%Project{} = sandbox, %User{} = actor) do
    parent = Projects.get_project!(sandbox.parent_id)
    {sandbox_workflows, parent_workflows} = workflows(sandbox, parent)
    sandbox_names = MapSet.new(sandbox_workflows, & &1.name)

    removed_ids =
      for w <- parent_workflows,
          not MapSet.member?(sandbox_names, w.name),
          do: w.id

    sandbox
    |> Sandboxes.merge(parent, actor, %{
      selected_workflow_ids: Enum.map(sandbox_workflows, & &1.id),
      deleted_target_workflow_ids: removed_ids,
      record_release: :promote
    })
    |> case do
      {:ok, _parent} = merged -> merged
      error -> normalize(error)
    end
  end

  defp workflows(sandbox, parent) do
    %{workflows: sandbox_workflows} = Repo.preload(sandbox, :workflows)
    %{workflows: parent_workflows} = Repo.preload(parent, :workflows)
    {sandbox_workflows, parent_workflows}
  end
end
