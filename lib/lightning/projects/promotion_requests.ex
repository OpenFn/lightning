defmodule Lightning.Projects.PromotionRequests do
  @moduledoc """
  Promotion requests: what a sandbox changes against its parent, recorded so
  it can be reviewed, then merged into the parent as a new version.

  Callers authorise first: `:create_promotion_request` on the sandbox to
  create one, and `:merge_sandbox` on the parent to merge it.
  """
  import Ecto.Query

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project
  alias Lightning.Projects.PromotionRequest
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo

  @doc """
  Records a request, under `id`, to promote what `sandbox` changes against its
  parent. Workflows the sandbox leaves unchanged are not listed.
  """
  @spec create(Project.t(), User.t(), Ecto.UUID.t()) ::
          {:ok, PromotionRequest.t()} | {:error, Ecto.Changeset.t()}
  def create(%Project{parent_id: parent_id} = sandbox, %User{} = actor, id)
      when is_binary(parent_id) do
    parent = Repo.get!(Project, parent_id)

    %PromotionRequest{}
    |> PromotionRequest.changeset(%{
      id: id,
      sandbox_id: sandbox.id,
      target_project_id: parent.id,
      created_by_id: actor.id,
      changes: changes(sandbox, parent)
    })
    |> Repo.insert()
  end

  @doc "The request `id` made from `sandbox_id`."
  @spec get(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, PromotionRequest.t()} | {:error, :not_found}
  def get(sandbox_id, id) do
    from(r in PromotionRequest,
      where: r.sandbox_id == ^sandbox_id and r.id == ^id
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      request -> {:ok, request}
    end
  end

  @doc "Whether an id is held by any promotion request."
  @spec exists?(Ecto.UUID.t()) :: boolean()
  def exists?(id),
    do: Repo.exists?(from r in PromotionRequest, where: r.id == ^id)

  @doc """
  Merges what the sandbox changes into its parent, as the sandbox stands now:
  new and changed workflows are copied, and workflows the sandbox removed are
  deleted from the parent. Each workflow brought across gets a promote release,
  the parent's new version of it. The sandbox stays.

  Returns `{:error, :already_merged}` for a merged request.
  """
  @spec merge(PromotionRequest.t(), User.t()) ::
          {:ok, PromotionRequest.t()}
          | {:error, :already_merged | Sandboxes.merge_error()}
          | {:error, atom(), Lightning.Extensions.Message.t()}
  def merge(%PromotionRequest{state: :merged}, _actor),
    do: {:error, :already_merged}

  def merge(%PromotionRequest{} = request, %User{} = actor) do
    sandbox = Repo.get!(Project, request.sandbox_id)
    target = Repo.get!(Project, request.target_project_id)
    preview = Sandboxes.merge_preview(sandbox, target)

    selected =
      for %{change: change, source_workflow_id: id} <- preview.workflows,
          change in [:new, :changed],
          do: id

    deleted =
      for %{change: :deleted, target_workflow_id: id} <- preview.workflows,
          do: id

    with {:ok, _target} <-
           Sandboxes.merge(sandbox, target, actor, %{
             selected_workflow_ids: selected,
             deleted_target_workflow_ids: deleted,
             record_release: :promote
           }) do
      request
      |> Ecto.Changeset.change(
        state: :merged,
        merged_by_id: actor.id,
        merged_at: DateTime.utc_now()
      )
      |> Repo.update()
    end
  end

  defp changes(sandbox, parent) do
    for %{change: change} = entry <-
          Sandboxes.merge_preview(sandbox, parent).workflows,
        change != :unchanged do
      Map.new(entry, fn
        {:change, value} -> {"change", Atom.to_string(value)}
        {key, value} -> {Atom.to_string(key), value}
      end)
    end
  end
end
