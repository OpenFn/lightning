defmodule LightningWeb.API.SandboxController do
  @moduledoc """
  Moving a sandbox's changes into another project. Only `/api/v3` routes to it.

      GET  /api/v3/projects/:project_id/changes?target_id=...
      POST /api/v3/projects/:project_id/merges
      POST /api/v3/projects/:project_id/promotions

  `:project_id` is the sandbox. `Lightning.Projects.SandboxChanges` says what
  each workflow's `change` means. A project with no parent has nothing to
  merge or promote, and answers 404 `not_found` to a caller permitted on it.

  The writes are for people only: the service account is refused before any
  lookup, since a merge records the person who made it.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.SandboxChanges
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.SandboxJSON

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action == :changes

  plug AuthorizeAction, {:project_users, :edit_project} when action == :merge

  plug AuthorizeAction,
       {:project_users, :edit_workflow}
       when action == :promote

  @merge_attributes [
    :target_id,
    :workflow_ids,
    :removed_workflow_ids,
    :credential_ids,
    :skip_collections
  ]

  @doc """
  Lists what the sandbox changes against `target_id`, a project in its
  workspace, or against its parent when there is no `target_id`. Anyone who can
  see the sandbox may. `meta.diverged` is `true` when the target changed any
  workflow since the sandbox was made, which a merge would overwrite.

  A `target_id` the caller can't see, or that isn't in the sandbox's
  workspace, is 400 `invalid_parameter` with a `not_found` entry.
  """
  @spec changes(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def changes(conn, _params) do
    with {:ok, sandbox} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, sandbox} <- sandbox(sandbox),
         {:ok, target} <- query_target(conn, sandbox) do
      render(conn, "changes.json",
        target: target,
        workflows: SandboxChanges.list(sandbox, target)
      )
    end
  end

  defp query_target(conn, sandbox) do
    case Request.param(conn, "target_id") do
      {_location, nil} ->
        {:ok, Projects.get_project!(sandbox.parent_id)}

      {location, _value} = param ->
        with {:ok, id} <- Request.id(param),
             %Project{} = target <- Projects.get_project(id),
             true <- visible?(conn, target),
             true <- SandboxChanges.mergeable_target?(sandbox, target) do
          {:ok, target}
        else
          {:error, _invalid} = invalid -> invalid
          _unseen -> Errors.refuse_parameters(not_found_parameter(location))
        end
    end
  end

  defp not_found_parameter({:parameter, name}) do
    {:error,
     {%{}, %{target_id: :string}}
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(
       String.to_atom(name),
       "names nothing you can see",
       code: :not_found
     )}
  end

  @doc """
  Merges the sandbox into `target_id`, a project in its workspace, then
  schedules the sandbox for deletion. Admins and owners of the sandbox may,
  when they are an editor or above on the target.

  The attributes: `target_id`, required; `workflow_ids`, the sandbox's
  workflows to bring across, every added or changed one by default;
  `removed_workflow_ids`, the target's workflows the sandbox removed that the
  merge should delete, none by default; `credential_ids`, the sandbox's
  credentials to link to the target; `skip_collections`, names of the
  sandbox's collections to leave out.

  When the target changed since the sandbox was made, the merge is refused
  with 409 `target_diverged` unless `meta.overwrite` is `true`. A target the
  caller can't see, or outside the workspace, is a 422 `not_found` entry at
  `target_id`; one where they are only a viewer is a `no_access` entry.

  Answers 200 with the workflows merged and when the sandbox will be deleted.
  """
  @spec merge(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge(conn, _params) do
    actor = conn.assigns.current_resource

    with :ok <- person(actor),
         {:ok, sandbox} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_project}
           ),
         {:ok, body} <-
           Request.document(conn, "merges",
             attributes: @merge_attributes,
             meta: [:overwrite]
           ),
         {:ok, sandbox} <- sandbox(sandbox),
         {:ok, opts, entries} <- merge_opts(body),
         {:ok, target, entries} <- body_target(body, sandbox, actor, entries),
         :ok <- Errors.refuse(body.entries ++ entries),
         :ok <- refuse_diverged(sandbox, target, body.meta["overwrite"]),
         {:ok, merged} <- SandboxChanges.merge(sandbox, target, actor, opts) do
      render(conn, "merge.json", merged: merged)
    end
  end

  defp merge_opts(body) do
    under = body.attributes_under

    {opts, entries} =
      Enum.reduce(
        [
          {"workflow_ids", :workflow_ids, :uuid},
          {"removed_workflow_ids", :removed_workflow_ids, :uuid},
          {"credential_ids", :credential_ids, :uuid},
          {"skip_collections", :skip_collections, :string}
        ],
        {%{}, []},
        fn {key, opt, kind}, {opts, entries} ->
          case Map.fetch(body.attributes, key) do
            :error ->
              {opts, entries}

            {:ok, list} ->
              if list_of?(list, kind),
                do: {Map.put(opts, opt, list), entries},
                else:
                  {opts,
                   [
                     Errors.entry(
                       under ++ [String.to_atom(key)],
                       {"must be a list of #{if kind == :uuid, do: "ids", else: "names"}",
                        code: :type}
                     )
                     | entries
                   ]}
          end
        end
      )

    {:ok, opts, entries}
  end

  defp list_of?(list, :uuid) when is_list(list),
    do: Enum.all?(list, &match?({:ok, _}, Request.id({[], &1})))

  defp list_of?(list, :string) when is_list(list),
    do: Enum.all?(list, &is_binary/1)

  defp list_of?(_value, _kind), do: false

  defp body_target(body, sandbox, actor, entries) do
    at = body.attributes_under ++ [:target_id]

    with value when is_binary(value) <- body.attributes["target_id"],
         {:ok, id} <- Request.id({[], value}),
         %Project{} = target <- Projects.get_project(id),
         true <- Projects.get_project_user_role(actor, target) != nil,
         true <- SandboxChanges.mergeable_target?(sandbox, target) do
      if Permissions.can?(:sandboxes, :merge_sandbox, actor, target),
        do: {:ok, target, entries},
        else:
          {:ok, nil,
           [
             Errors.entry(
               at,
               {"needs editor or above on this project", code: :no_access}
             )
             | entries
           ]}
    else
      nil when not is_map_key(body.attributes, "target_id") ->
        {:ok, nil,
         [Errors.entry(at, {"can't be blank", code: :required}) | entries]}

      _unusable ->
        {:ok, nil, [Errors.entry(at, Errors.not_visible()) | entries]}
    end
  end

  defp refuse_diverged(_sandbox, _target, true), do: :ok

  defp refuse_diverged(sandbox, target, _overwrite) do
    if Projects.MergeProjects.has_diverged?(sandbox, target),
      do: {:error, LightningWeb.API.Problem.new(:target_diverged)},
      else: :ok
  end

  @doc """
  Promotes everything the sandbox changes against its parent into the parent,
  as a new version of each workflow, including the workflows the sandbox
  removed. The sandbox stays. Editors of the sandbox may, when they are an
  editor or above on the parent; anyone else is 403 `forbidden`.

  Takes no body, or an empty object. Answers 200 with the workflows promoted, or 422 `invalid`
  when the sandbox changes nothing.
  """
  @spec promote(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def promote(conn, _params) do
    actor = conn.assigns.current_resource

    with :ok <- person(actor),
         {:ok, sandbox} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_workflow}
           ),
         :ok <- Request.check_object(conn.body_params),
         {:ok, sandbox} <- sandbox(sandbox),
         :ok <- may_merge_into_parent(actor, sandbox) do
      case SandboxChanges.promote(sandbox, actor) do
        {:ok, promoted} ->
          render(conn, "promotion.json", promoted: promoted)

        {:error, :nothing_to_promote} ->
          Errors.refuse([
            Errors.entry(
              [],
              {"the sandbox changes nothing against its parent", code: :invalid}
            )
          ])

        error ->
          error
      end
    end
  end

  defp may_merge_into_parent(actor, sandbox) do
    parent = Projects.get_project!(sandbox.parent_id)

    if Permissions.can?(:sandboxes, :merge_sandbox, actor, parent),
      do: :ok,
      else: {:error, :forbidden}
  end

  defp person(%User{}), do: :ok
  defp person(_service_account), do: {:error, :forbidden}

  defp sandbox(%Project{parent_id: nil}), do: {:error, :not_found}
  defp sandbox(%Project{} = sandbox), do: {:ok, sandbox}

  defp visible?(conn, target) do
    case Target.project(
           conn.assigns.scope,
           target,
           {:project_users, :access_project}
         ) do
      {:ok, _project} -> true
      _refused -> false
    end
  end
end
