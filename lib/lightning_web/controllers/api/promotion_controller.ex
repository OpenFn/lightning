defmodule LightningWeb.API.PromotionController do
  @moduledoc """
  Promotes a sandbox's changes into its parent. Only `/api/v3` routes here.

      POST /api/v3/projects/:project_id/promotions

  `:project_id` is the sandbox. The body is an optional `promotions` resource
  document; `{"data": {"type": "promotions"}, "meta": {"dry_run": true}}` lists the changes without merging.

  The answer lists what the sandbox changes against its parent, one entry per
  workflow with its `name`, its `change` (`added`, `changed` or `removed`)
  and its `workflow_id`. Without `dry_run` those changes, removals included,
  are merged into the parent, each workflow brought across becoming a new
  promoted version there, and the answer is 201. A dry run answers 200.

  The caller needs editor on the sandbox and on its parent. A project in main
  is 409 `not_a_sandbox`; a sandbox with nothing to promote is 409
  `no_changes`.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.Message
  alias Lightning.Policies.Permissions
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

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.PromotionJSON

  plug AuthorizeAction,
       {:project_users, :create_workflow}
       when action == :create

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person_only(scope),
         {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow}
           ),
         {:ok, dry_run?} <- read_promotion(conn),
         {:ok, parent} <- parent_of(scope, sandbox),
         {:ok, changes} <- promote(sandbox, parent, scope.actor, dry_run?) do
      conn
      |> put_status(if dry_run?, do: :ok, else: :created)
      |> render("show.json",
        sandbox: sandbox,
        parent: parent,
        changes: changes,
        dry_run: dry_run?
      )
    else
      {:error, :no_changes} ->
        {:error, Problem.new(:no_changes)}

      {:error, %Message{} = message} ->
        {:error, :exceeds_limit, message}

      {:error, :merge_failed} ->
        {:error, Problem.new(:internal)}

      other ->
        other
    end
  end

  # The promotion records the user who did it; the service account isn't one.
  defp person_only(%Scope{actor: %User{}}), do: :ok
  defp person_only(_scope), do: {:error, :forbidden}

  # The body is optional: an empty one is a promotion.
  defp read_promotion(%{body_params: params}) when params == %{},
    do: {:ok, false}

  defp read_promotion(conn) do
    with {:ok, body} <-
           Request.document(conn, "promotions", attributes: [], meta: [:dry_run]) do
      changeset =
        cast({%{dry_run: false}, %{dry_run: :boolean}}, body.meta, [:dry_run])

      with :ok <-
             Errors.refuse(
               body.entries ++
                 Errors.from_changeset(changeset, %{}, under: body.meta_under)
             ),
           do: {:ok, get_field(changeset, :dry_run)}
    end
  end

  defp parent_of(_scope, %Project{parent_id: nil}),
    do: {:error, Problem.new(:not_a_sandbox)}

  # Editor on the parent too, since the changes land there.
  defp parent_of(scope, %Project{parent_id: parent_id}) do
    with {:ok, parent_scope} <- Scope.fetch(scope, parent_id),
         :ok <-
           Permissions.permit(
             :project_users,
             :create_workflow,
             parent_scope,
             parent_scope.project
           ) do
      {:ok, parent_scope.project}
    else
      _refused -> {:error, :forbidden}
    end
  end

  defp promote(sandbox, parent, _actor, true),
    do: {:ok, Sandboxes.promotion_changes(sandbox, parent)}

  defp promote(sandbox, parent, actor, false),
    do: Sandboxes.promote(sandbox, parent, actor)
end
