defmodule LightningWeb.API.SandboxMergeController do
  @moduledoc """
  Merges a sandbox into another project of its workspace. Only `/api/v3`
  routes here.

      POST /api/v3/projects/:project_id/merges

  `:project_id` is the sandbox. The body is a `merges` resource document:

      {"data": {"type": "merges", "attributes": {
         "target_id": "...",
         "workflow_ids": ["..."],
         "credential_ids": ["..."],
         "collection_names": ["..."]
       }},
       "meta": {"confirm_diverged": true}}

  `target_id` is required. `workflow_ids` names the sandbox's workflows to
  bring across; left out, every workflow comes and the target's workflows the
  sandbox lacks are removed. `credential_ids` names the sandbox's own
  credentials to attach to the target. `collection_names` names the sandbox's
  collections to create, empty, in the target; left out, every one the target
  lacks is created.

  A project in main has nothing to merge: 409 `not_a_sandbox`, once the body
  has been read.

  The caller needs admin or owner on the sandbox and editor on the target. A
  target they can't see, or that isn't in the sandbox's workspace, is a 422
  entry at `#/data/attributes/target_id`.

  When a workflow changed in the target since the sandbox was made, the merge
  is refused with 409 `target_diverged`, one `diverged` entry per workflow,
  unless `meta.confirm_diverged` is `true`.

  A GitHub-connected target is synced before and after. Workflows open in the
  editor are reset to the merged version. The sandbox is then scheduled for
  deletion. Answers 200 with the target project.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.Message
  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.MergeProjects
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Scope
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.ProjectJSON

  plug AuthorizeAction, {:project_users, :edit_project} when action == :create

  @attributes [:target_id, :workflow_ids, :credential_ids, :collection_names]
  @types %{
    target_id: Ecto.UUID,
    workflow_ids: {:array, Ecto.UUID},
    credential_ids: {:array, Ecto.UUID},
    collection_names: {:array, :string}
  }

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person_only(scope),
         {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_project}
           ),
         {:ok, body} <-
           Request.document(conn, "merges",
             attributes: @attributes,
             meta: [:confirm_diverged]
           ),
         :ok <- sandbox_only(sandbox),
         {:ok, attrs, confirm?} <- read_merge(body),
         {:ok, target} <- merge_target(scope, sandbox, attrs.target_id, body),
         :ok <- check_divergence(sandbox, target, confirm?),
         {:ok, %{target: merged}} <-
           Sandboxes.merge_and_retire(
             sandbox,
             target,
             scope.actor,
             merge_opts(sandbox, target, attrs)
           ) do
      render(conn, "show.json",
        project: Projects.get_project_with_users!(merged.id),
        conn: conn
      )
    else
      # A plan limit the merge would exceed.
      {:error, %Message{} = message} ->
        {:error, :exceeds_limit, message}

      # Logged where it failed; nothing the client sent explains it.
      {:error, :merge_failed} ->
        {:error, Problem.new(:internal)}

      other ->
        other
    end
  end

  # The merge records the user who did it; the service account isn't one.
  defp person_only(%Scope{actor: %User{}}), do: :ok
  defp person_only(_scope), do: {:error, :forbidden}

  defp sandbox_only(project) do
    if Project.sandbox?(project),
      do: :ok,
      else: {:error, Problem.new(:not_a_sandbox)}
  end

  defp read_merge(body) do
    changeset =
      {%{}, @types}
      |> cast(body.attributes, @attributes)
      |> validate_required([:target_id])

    confirm =
      {%{confirm_diverged: false}, %{confirm_diverged: :boolean}}
      |> cast(body.meta, [:confirm_diverged])

    entries =
      body.entries ++
        Errors.from_changeset(changeset, %{}, under: body.attributes_under) ++
        Errors.from_changeset(confirm, %{}, under: body.meta_under)

    with :ok <- Errors.refuse(entries) do
      {:ok, apply_changes(changeset), get_field(confirm, :confirm_diverged)}
    end
  end

  # A target the caller may not write to, or outside the workspace, is a
  # reference in the body they can't use.
  defp merge_target(scope, sandbox, target_id, body) do
    refuse =
      Errors.refuse([
        Errors.entry(body.attributes_under ++ [:target_id], Errors.not_visible())
      ])

    with {:ok, target_scope} <- Scope.fetch(scope, target_id),
         :ok <-
           Permissions.permit(
             :project_users,
             :create_workflow,
             target_scope,
             target_scope.project
           ),
         true <- Sandboxes.mergeable_target?(sandbox, target_scope.project) do
      {:ok, target_scope.project}
    else
      _ -> refuse
    end
  end

  defp check_divergence(_sandbox, _target, true), do: :ok

  defp check_divergence(sandbox, target, false) do
    case MergeProjects.diverged_workflows(sandbox, target) do
      [] ->
        :ok

      names ->
        {:error,
         Problem.new(:target_diverged,
           errors:
             Enum.map(
               names,
               &Errors.entry(
                 [:meta, :confirm_diverged],
                 {"workflow #{inspect(&1)} changed in the target",
                  code: :diverged}
               )
             )
         )}
    end
  end

  defp merge_opts(sandbox, target, attrs) do
    skip =
      case attrs[:collection_names] do
        nil ->
          []

        names ->
          Sandboxes.preview_collections(sandbox, target).to_create -- names
      end

    %{
      selected_workflow_ids: attrs[:workflow_ids],
      selected_credential_ids: attrs[:credential_ids] || [],
      skip_collections: skip
    }
  end
end
