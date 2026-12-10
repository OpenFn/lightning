defmodule Lightning.Projects.PromotionRequests do
  @moduledoc """
  Promotion requests: a sandbox's changes against its parent, recorded so they
  can be reviewed and then merged into the parent as a new version.

  What a sandbox changes is worked out by workflow name, as a sandbox merge
  matches workflows:

    * `added` - in the sandbox, not in the parent
    * `changed` - in both, and the sandbox's has moved on from the version it
      was made from
    * `removed` - in the parent but no longer in the sandbox, and not added to
      the parent after the sandbox was made

  Merging carries every listed change, removals included, and records the
  merge as a release of the parent's workflows.
  """
  import Ecto.Query

  alias Lightning.Accounts.User
  alias Lightning.Projects.MergeProjects
  alias Lightning.Projects.Project
  alias Lightning.Projects.PromotionRequest
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo

  @type change :: %{
          workflow_id: Ecto.UUID.t(),
          name: String.t(),
          change: :added | :changed | :removed
        }

  @doc """
  What `sandbox` changes against `parent`, sorted by workflow name. A
  workflow's id is the sandbox's for `added` and `changed`, the parent's for
  `removed`.
  """
  @spec changes(Project.t(), Project.t()) :: [change()]
  def changes(%Project{} = sandbox, %Project{} = parent) do
    sandbox = Repo.preload(sandbox, :workflows, force: true)
    parent = Repo.preload(parent, :workflows, force: true)

    parent_names = MapSet.new(parent.workflows, & &1.name)
    sandbox_names = MapSet.new(sandbox.workflows, & &1.name)
    changed = MapSet.new(MergeProjects.diverged_workflows(parent, sandbox))

    from_sandbox =
      for workflow <- sandbox.workflows,
          change = sandbox_change(workflow, parent_names, changed),
          change != nil,
          do: %{workflow_id: workflow.id, name: workflow.name, change: change}

    removed =
      for workflow <- parent.workflows,
          not MapSet.member?(sandbox_names, workflow.name),
          not added_after?(workflow, sandbox),
          do: %{workflow_id: workflow.id, name: workflow.name, change: :removed}

    Enum.sort_by(from_sandbox ++ removed, & &1.name)
  end

  defp sandbox_change(workflow, parent_names, changed) do
    cond do
      not MapSet.member?(parent_names, workflow.name) -> :added
      MapSet.member?(changed, workflow.name) -> :changed
      true -> nil
    end
  end

  defp added_after?(%{inserted_at: %DateTime{} = at}, %{
         inserted_at: %DateTime{} = forked
       }),
       do: DateTime.compare(at, forked) == :gt

  defp added_after?(_workflow, _sandbox), do: false

  @doc """
  Opens a promotion request from `sandbox` into its parent.
  """
  @spec create(Project.t(), User.t() | term()) ::
          {:ok, PromotionRequest.t()} | {:error, Ecto.Changeset.t()}
  def create(%Project{parent_id: parent_id} = sandbox, actor)
      when is_binary(parent_id) do
    %PromotionRequest{}
    |> Ecto.Changeset.change(%{
      sandbox_id: sandbox.id,
      parent_id: parent_id,
      created_by_id: user_id(actor)
    })
    |> Repo.insert()
    |> preloaded()
  end

  defp preloaded({:ok, request}),
    do: {:ok, Repo.preload(request, [:sandbox, :parent], force: true)}

  defp preloaded(error), do: error

  defp user_id(%User{id: id}), do: id
  defp user_id(_service_account), do: nil

  @doc """
  The promotion request `id` from `sandbox_id`, with its sandbox and parent,
  for the API's lookup.
  """
  @spec fetch(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, PromotionRequest.t()} | {:error, :not_found}
  def fetch(sandbox_id, id) do
    case Repo.one(
           from r in PromotionRequest,
             where: r.id == ^id and r.sandbox_id == ^sandbox_id
         ) do
      nil -> {:error, :not_found}
      request -> preloaded({:ok, request})
    end
  end

  @doc """
  Merges an open request's changes into the parent, removals included, and
  marks it merged. A request already merged is `{:error, :already_merged}`.
  """
  @spec merge(PromotionRequest.t(), User.t()) ::
          {:ok, PromotionRequest.t()}
          | {:error, :already_merged | Sandboxes.merge_error()}
  def merge(%PromotionRequest{state: :merged}, _actor),
    do: {:error, :already_merged}

  def merge(%PromotionRequest{} = request, %User{} = actor) do
    %{sandbox: sandbox, parent: parent} =
      Repo.preload(request, [:sandbox, :parent])

    changes = changes(sandbox, parent)

    {removed, carried} = Enum.split_with(changes, &(&1.change == :removed))

    opts = %{
      selected_workflow_ids: Enum.map(carried, & &1.workflow_id),
      deleted_target_workflow_ids: Enum.map(removed, & &1.workflow_id),
      record_release: :promote,
      reconcile_collaboration: true
    }

    with {:ok, _parent} <- Sandboxes.merge(sandbox, parent, actor, opts) do
      request
      |> Ecto.Changeset.change(%{
        state: :merged,
        merged_at: DateTime.utc_now(),
        merged_by_id: actor.id
      })
      |> Repo.update()
      |> preloaded()
    end
  end
end
