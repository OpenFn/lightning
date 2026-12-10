defmodule Lightning.Projects.SandboxChanges do
  @moduledoc """
  What a sandbox changes against another project in its workspace, and the
  two ways those changes reach it: a merge, which retires the sandbox
  afterwards, and a promotion into the sandbox's parent, which keeps it.

  Workflows are matched by name, as `Lightning.Projects.MergeProjects` matches
  them. Each one the comparison names is:

    * `:added` - in the sandbox, not in the target
    * `:changed` - in both, and changed in the sandbox since it was made
    * `:unchanged` - in both, and not changed in the sandbox
    * `:removed` - in the target and gone from the sandbox. A workflow the
      target gained after the sandbox was made was never in it, so it is not
      listed.

  A workflow is `diverged` when the target changed it since the sandbox was
  made, so merging would overwrite that change.

  The sandbox page (`LightningWeb.SandboxLive.Index`) builds the same list for
  its merge dialog.
  """
  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias Lightning.Projects.MergeProjects
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.VersionControl

  @type change :: :added | :changed | :unchanged | :removed

  @type entry :: %{
          id: Ecto.UUID.t(),
          name: String.t(),
          change: change(),
          diverged: boolean()
        }

  @doc """
  Whether `target` is a project `sandbox` may merge into: one in the same
  workspace that isn't the sandbox, one of its own sandboxes, or scheduled for
  deletion.
  """
  @spec mergeable_target?(Project.t(), Project.t()) :: boolean()
  def mergeable_target?(%Project{} = sandbox, %Project{} = target) do
    Project.sandbox?(sandbox) and target.id != sandbox.id and
      is_nil(target.scheduled_deletion) and
      Projects.root_of(target).id == Projects.root_of(sandbox).id and
      target.id not in Projects.descendant_ids([sandbox.id])
  end

  @doc """
  The workflows `sandbox` changes against `target`, sorted by name.
  """
  @spec list(Project.t(), Project.t()) :: [entry()]
  def list(%Project{} = sandbox, %Project{} = target) do
    sandbox = Repo.preload(sandbox, :workflows, force: true)
    target = Repo.preload(target, :workflows, force: true)

    changed = MapSet.new(MergeProjects.diverged_workflows(target, sandbox))
    diverged = MapSet.new(MergeProjects.diverged_workflows(sandbox, target))
    target_names = MapSet.new(target.workflows, & &1.name)
    sandbox_names = MapSet.new(sandbox.workflows, & &1.name)

    in_sandbox =
      for workflow <- sandbox.workflows do
        change =
          cond do
            not MapSet.member?(target_names, workflow.name) -> :added
            MapSet.member?(changed, workflow.name) -> :changed
            true -> :unchanged
          end

        %{
          id: workflow.id,
          name: workflow.name,
          change: change,
          diverged: MapSet.member?(diverged, workflow.name)
        }
      end

    removed =
      for workflow <- target.workflows,
          not MapSet.member?(sandbox_names, workflow.name),
          not added_after_fork?(workflow, sandbox),
          do: %{
            id: workflow.id,
            name: workflow.name,
            change: :removed,
            diverged: false
          }

    Enum.sort_by(in_sandbox ++ removed, & &1.name)
  end

  defp added_after_fork?(workflow, sandbox),
    do: DateTime.compare(workflow.inserted_at, sandbox.inserted_at) == :gt

  @doc """
  Merges `sandbox` into `target`, then schedules the sandbox for deletion.

  `opts`:

    * `:workflow_ids` - the sandbox's workflows to bring across; defaults to
      every one that is added or changed
    * `:removed_workflow_ids` - the target's workflows, among those the
      sandbox removed, to delete; defaults to none
    * `:credential_ids` - the sandbox's credentials to link to the target
    * `:skip_collections` - names of the sandbox's collections to leave out

  A target connected to GitHub is synced to its repo before and after the
  merge. Workflows open in the editor are reset to the merged version by the
  merge itself.

  Answers `{:ok, %{target: target, sandbox: scheduled_sandbox, workflows:
  entries}}`, where `entries` are those the merge brought across or removed.
  """
  @spec merge(Project.t(), Project.t(), User.t(), map()) ::
          {:ok, map()} | {:error, term()}
  def merge(%Project{} = sandbox, %Project{} = target, %User{} = actor, opts) do
    entries = list(sandbox, target)

    workflow_ids =
      Map.get_lazy(opts, :workflow_ids, fn ->
        for %{change: c, id: id} <- entries, c in [:added, :changed], do: id
      end)

    removed_ids = Map.get(opts, :removed_workflow_ids, [])

    merge_opts = %{
      selected_workflow_ids: workflow_ids,
      deleted_target_workflow_ids: removed_ids,
      selected_credential_ids: Map.get(opts, :credential_ids, []),
      skip_collections: Map.get(opts, :skip_collections, [])
    }

    sync_to_github(target, "pre-merge commit")

    with {:ok, target} <- Sandboxes.merge(sandbox, target, actor, merge_opts) do
      sync_to_github(target, "Merged sandbox #{sandbox.name}")
      Projects.SandboxPromExPlugin.fire_sandbox_merged_event()

      {:ok, scheduled} = Sandboxes.schedule_sandbox_deletion(sandbox, actor)

      {:ok,
       %{
         target: target,
         sandbox: scheduled,
         workflows:
           Enum.filter(entries, &(&1.id in workflow_ids or &1.id in removed_ids))
       }}
    end
  end

  @doc """
  Promotes every change `sandbox` makes against its parent into the parent, as
  a new version of each workflow, removals included. The sandbox stays.

  Answers `{:ok, %{target: parent, workflows: entries}}` with the entries
  promoted, or `{:error, :nothing_to_promote}` when the sandbox changes
  nothing.
  """
  @spec promote(Project.t(), User.t()) :: {:ok, map()} | {:error, term()}
  def promote(%Project{parent_id: parent_id} = sandbox, %User{} = actor)
      when is_binary(parent_id) do
    parent = Projects.get_project!(parent_id)

    promoted =
      Enum.filter(list(sandbox, parent), &(&1.change != :unchanged))

    workflow_ids = for %{change: c, id: id} <- promoted, c != :removed, do: id
    removed_ids = for %{change: :removed, id: id} <- promoted, do: id

    merge_opts =
      %{
        selected_workflow_ids: workflow_ids,
        deleted_target_workflow_ids: removed_ids
      }
      |> then(fn opts ->
        if workflow_ids == [],
          do: opts,
          else: Map.put(opts, :record_release, :promote)
      end)

    if promoted == [] do
      {:error, :nothing_to_promote}
    else
      with {:ok, parent} <- Sandboxes.merge(sandbox, parent, actor, merge_opts) do
        {:ok, %{target: parent, workflows: promoted}}
      end
    end
  end

  defp sync_to_github(project, message) do
    with %{} = connection <-
           VersionControl.get_repo_connection_for_project(project.id) do
      VersionControl.initiate_sync(connection, message)
    end
  end
end
