defmodule LightningWeb.API.SandboxController do
  @moduledoc """
  Merging sandboxes, on `/api/v3` only. The path's `:project_id` is the sandbox.

      POST /api/v3/projects/:project_id/merge
      GET  /api/v3/projects/:project_id/promotion
      POST /api/v3/projects/:project_id/promotion

  `merge` merges the sandbox into another project of its workspace and
  schedules the sandbox for deletion. It needs admin or owner on the sandbox
  and editor or above on the target. The body is a `sandbox-merges` resource
  document: `target_project_id` (required), and optionally `workflow_ids`,
  `credential_ids` and `collections` (names) to bring across, all by default.
  When workflows in the target changed since the sandbox was made, it answers
  409 `target_diverged`, one `diverged` entry per workflow, unless
  `meta.accept_divergence` is `true`. Answers 200 with the target project.

  `promotion` (GET) lists what the sandbox changes against its parent, and
  (POST) merges all of it into the parent as a new version, the workflows the
  sandbox removed included. Both need editor or above on the sandbox, and the
  POST editor or above on the parent too. The sandbox stays.

  A project that isn't a sandbox is 409 `not_a_sandbox`. Merges record a
  person, so the service account is refused (403).
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Policies.Permissions
  alias Lightning.Projects.Project
  alias Lightning.Projects.SandboxMerges
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.SandboxJSON

  @merge {:project_users, :edit_project}
  @promote {:project_users, :edit_workflow}

  plug AuthorizeAction, @merge when action == :merge
  plug AuthorizeAction, @promote when action in [:preview_promotion, :promote]

  @target [:data, :attributes, :target_project_id]

  @spec merge(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge(conn, _params) do
    with {:ok, user} <- person(conn),
         {:ok, project} <- project(conn, @merge),
         {:ok, body} <-
           Request.document(conn, "sandbox-merges",
             attributes: [
               :target_project_id,
               :workflow_ids,
               :credential_ids,
               :collections
             ],
             meta: [:accept_divergence]
           ),
         {:ok, sandbox} <- ensure_sandbox(project),
         {:ok, target} <- merge_target(sandbox, user, body),
         :ok <- refuse_diverged(sandbox, target, body.meta),
         {:ok, merged} <-
           SandboxMerges.merge_into(sandbox, target, user, %{
             workflow_ids: body.attributes["workflow_ids"],
             credential_ids: body.attributes["credential_ids"],
             collections: body.attributes["collections"]
           }) do
      render(conn, :project, project: merged, conn: conn)
    end
  end

  @spec preview_promotion(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def preview_promotion(conn, _params) do
    with {:ok, project} <- project(conn, @promote),
         {:ok, sandbox} <- ensure_sandbox(project) do
      render(conn, :promotion,
        sandbox: sandbox,
        changes: SandboxMerges.promotion_changes(sandbox)
      )
    end
  end

  @spec promote(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def promote(conn, _params) do
    with {:ok, user} <- person(conn),
         {:ok, project} <- project(conn, @promote),
         :ok <- Request.check_object(conn.body_params),
         {:ok, sandbox} <- ensure_sandbox(project),
         changes = SandboxMerges.promotion_changes(sandbox),
         :ok <- may_merge_into(user, changes.parent),
         {:ok, parent} <- SandboxMerges.promote(sandbox, user) do
      render(conn, :project, project: parent, conn: conn, changes: changes)
    end
  end

  defp project(conn, permission),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        permission
      )

  defp ensure_sandbox(project) do
    if Project.sandbox?(project),
      do: {:ok, project},
      else: {:error, :not_a_sandbox}
  end

  defp may_merge_into(user, project) do
    if Permissions.can?(:sandboxes, :merge_sandbox, user, project),
      do: :ok,
      else: {:error, :forbidden}
  end

  defp person(conn) do
    case conn.assigns.current_resource do
      %User{} = user -> {:ok, user}
      _service_account -> {:error, :forbidden}
    end
  end

  defp merge_target(sandbox, user, body) do
    id = body.attributes["target_project_id"]

    refuse = fn error ->
      Errors.refuse(body.entries ++ [Errors.entry(@target, error)])
    end

    cond do
      is_nil(id) ->
        refuse.({"can't be blank", code: :required})

      not is_binary(id) or not Lightning.Validators.valid_uuid?(id) ->
        refuse.(Errors.not_visible())

      true ->
        with :ok <- Errors.refuse(body.entries) do
          case SandboxMerges.fetch_in_workspace(sandbox, id) do
            {:ok, target} ->
              if Permissions.can?(:sandboxes, :merge_sandbox, user, target),
                do: {:ok, target},
                else:
                  refuse.({"you need editor or above on it", code: :no_access})

            {:error, :not_found} ->
              refuse.(Errors.not_visible())
          end
        end
    end
  end

  defp refuse_diverged(sandbox, target, meta) do
    case {meta["accept_divergence"], SandboxMerges.diverged(sandbox, target)} do
      {true, _diverged} ->
        :ok

      {_no, []} ->
        :ok

      {_no, names} ->
        entries =
          for name <- names,
              do:
                Errors.entry(
                  @target,
                  {~s(workflow "%{name}" changed in the target since the sandbox was made),
                   code: :diverged, name: name}
                )

        {:error, Problem.new(:target_diverged, errors: entries)}
    end
  end
end
