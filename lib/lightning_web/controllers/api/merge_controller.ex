defmodule LightningWeb.API.MergeController do
  @moduledoc """
  Merging a sandbox into another project in its workspace. v3 only.

      POST /api/v3/projects/:id/merges

  `:id` is the sandbox. The body is a `merges` document:

      {"data": {"type": "merges", "attributes": {
         "target_id": "<project id>",
         "workflow_ids": ["<sandbox workflow id>", ...],
         "credential_ids": ["<sandbox credential id>", ...],
         "collection_names": ["patients", ...]}},
       "meta": {"allow_diverged": true}}

  Only `target_id` is required. Without `workflow_ids` every workflow comes
  across; without `credential_ids` no sandbox-only credential does; without
  `collection_names` every collection the target lacks is created, empty.

  The caller needs admin on the sandbox and editor on the target, and must be a
  person: the service account is refused 403, since a merge is audited against
  a user. A target the caller can't edit, or that isn't in the sandbox's
  workspace, is 422 with a `not_found` entry at `#/data/attributes/target_id`.
  A main project in the path is 409 `not_a_sandbox`.

  When the target changed since the sandbox was made, the merge is refused with
  409 `target_diverged`, naming the changed workflows in `diverged_workflows`,
  until the caller sends `meta.allow_diverged: true`.

  A GitHub-connected target is synced to its repo before and after, workflows
  open in the target's editor are reset to the merged version, and the sandbox
  is scheduled for deletion. Answers 200 with the target project, and the
  sandbox's `scheduled_deletion` in `meta`.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MergeJSON

  plug AuthorizeAction, {:project_users, :edit_project} when action == :create

  @types %{
    target_id: :binary_id,
    workflow_ids: {:array, :binary_id},
    credential_ids: {:array, :binary_id},
    collection_names: {:array, :string}
  }

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, actor} <- person(conn.assigns.current_resource),
         {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:project_users, :edit_project}
           ),
         :ok <- sandbox_only(sandbox),
         {:ok, body} <-
           Request.document(conn, "merges",
             attributes: Map.keys(@types),
             meta: [:allow_diverged]
           ),
         attributes =
           {%{}, @types}
           |> cast(body.attributes, Map.keys(@types))
           |> validate_required([:target_id]),
         meta =
           {%{allow_diverged: false}, %{allow_diverged: :boolean}}
           |> cast(body.meta, [:allow_diverged]),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(attributes, %{},
                 under: body.attributes_under
               ) ++
               Errors.from_changeset(meta, %{}, under: body.meta_under)
           ),
         {:ok, target} <-
           target(scope, sandbox, get_field(attributes, :target_id)) do
      opts =
        %{
          allow_diverged: get_field(meta, :allow_diverged),
          selected_credential_ids: get_field(attributes, :credential_ids) || []
        }
        |> put_workflows(get_field(attributes, :workflow_ids))
        |> put_collections(
          sandbox,
          target,
          get_field(attributes, :collection_names)
        )

      case Sandboxes.merge_and_retire(sandbox, target, actor, opts) do
        {:ok, target, sandbox} ->
          render(conn, "show.json",
            project: target,
            sandbox: sandbox,
            conn: conn
          )

        {:error, :target_diverged, names} ->
          {:error,
           Problem.new(:target_diverged,
             extensions: %{diverged_workflows: names}
           )}

        {:error, :merge_failed} ->
          {:error, Problem.new(:internal)}

        {:error, other} ->
          {:error, other}
      end
    end
  end

  defp person(%User{} = user), do: {:ok, user}
  defp person(_service_account), do: {:error, :forbidden}

  defp sandbox_only(%Project{parent_id: nil}), do: {:error, :not_a_sandbox}
  defp sandbox_only(_sandbox), do: :ok

  # A target the caller can't edit or reach is a reference in the body that
  # names nothing they can use.
  defp target(scope, sandbox, target_id) do
    with {:ok, target} <-
           Target.project(
             scope,
             {[:data, :attributes, :target_id], target_id},
             {:project_users, :edit_workflow}
           ),
         true <- Sandboxes.mergeable_target?(sandbox, target) do
      {:ok, target}
    else
      _refused ->
        Errors.refuse([
          Errors.entry([:data, :attributes, :target_id], Errors.not_visible())
        ])
    end
  end

  defp put_workflows(opts, nil), do: opts
  defp put_workflows(opts, ids), do: Map.put(opts, :selected_workflow_ids, ids)

  defp put_collections(opts, _sandbox, _target, nil), do: opts

  defp put_collections(opts, sandbox, target, names) do
    %{to_create: missing} = Sandboxes.preview_collections(sandbox, target)
    Map.put(opts, :skip_collections, missing -- names)
  end
end
