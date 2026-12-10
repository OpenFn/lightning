defmodule LightningWeb.API.GithubSyncController do
  @moduledoc """
  Saves a workflow and pushes its project to the GitHub repo it is connected
  to, as the workflow editor's "save and sync" does. Only `/api/v3` routes
  here.

      POST /api/v3/projects/:project_id/workflows/:id/github-syncs

  The body is a `github-syncs` resource document:

      {"data": {"type": "github-syncs", "attributes": {
         "commit_message": "Fix the mapping",
         "workflow": {"name": "...", "jobs": [...], "triggers": [...], "edges": [...]}
       }}}

  `commit_message` is required. `workflow` is optional and takes what
  `PATCH /api/projects/:project_id/workflows/:id` takes; without it the
  workflow is pushed as it is saved.

  The caller needs editor. Checked in this order after permission: the
  instance must have GitHub set up (501 `not_implemented`), the project must
  be connected to a repo (409 `not_connected`), and the workflow must not be
  open in the editor (409 `being_edited`); then the body (422). The push runs
  in GitHub Actions, so a sync that GitHub accepted answers 202 with the
  workflow. If GitHub refuses it, the save stands and the answer is 502
  `github_refused`.
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.Extensions.Message
  alias Lightning.Policies.Permissions
  alias Lightning.Scope
  alias Lightning.VersionControl
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.WorkflowJSON

  plug AuthorizeAction,
       {:project_users, :initiate_github_sync}
       when action == :create

  @graph [edges: [], jobs: [], triggers: []]

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, workflow} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2, include: @graph)
           ),
         :ok <- may_sync(scope, workflow),
         :ok <- github_enabled(),
         {:ok, repo_connection} <- repo_connection(workflow.project_id),
         :ok <- refuse_being_edited(workflow),
         {:ok, body} <-
           Request.document(conn, "github-syncs",
             attributes: [:commit_message, :workflow]
           ),
         {:ok, message, changes} <- read_sync(body),
         {:ok, saved} <- save(workflow, changes, conn, body),
         :ok <- push_to_github(repo_connection, message) do
      {:ok, saved} =
        Workflows.get_workflow_for_project(saved.project_id, saved.id,
          include: @graph
        )

      conn
      |> put_status(:accepted)
      |> render("show.json", workflow: saved)
    end
  end

  # Editing the workflow and syncing the project are separate actions, both an
  # editor's today; asking for both keeps them so if either rule moves.
  defp may_sync(scope, workflow) do
    with {:ok, project_scope} <-
           Scope.fetch(scope, workflow.project_id),
         do:
           Permissions.permit(
             :project_users,
             :initiate_github_sync,
             project_scope,
             project_scope.project
           )
  end

  defp github_enabled do
    if VersionControl.github_enabled?(),
      do: :ok,
      else: {:error, Problem.new(:not_implemented)}
  end

  defp repo_connection(project_id) do
    case VersionControl.get_repo_connection_for_project(project_id) do
      nil -> {:error, Problem.new(:not_connected)}
      repo_connection -> {:ok, repo_connection}
    end
  end

  defp refuse_being_edited(workflow) do
    if Presence.has_any_presence?(workflow),
      do: {:error, :being_edited},
      else: :ok
  end

  defp read_sync(body) do
    at = body.attributes_under

    entries =
      case body.attributes["commit_message"] do
        message when is_binary(message) and message != "" ->
          []

        nil ->
          [
            Errors.entry(
              at ++ [:commit_message],
              {"can't be blank", validation: :required}
            )
          ]

        "" ->
          [
            Errors.entry(
              at ++ [:commit_message],
              {"can't be blank", validation: :required}
            )
          ]

        _other ->
          [
            Errors.entry(
              at ++ [:commit_message],
              {"is invalid", type: :string, validation: :cast}
            )
          ]
      end

    workflow_entries =
      case body.attributes["workflow"] do
        nil ->
          []

        %{} ->
          []

        _other ->
          [
            Errors.entry(
              at ++ [:workflow],
              {"is invalid", type: :map, validation: :cast}
            )
          ]
      end

    with :ok <- Errors.refuse(body.entries ++ entries ++ workflow_entries) do
      {:ok, body.attributes["commit_message"], body.attributes["workflow"]}
    end
  end

  defp save(workflow, nil, _conn, _body), do: {:ok, workflow}

  # As `LightningWeb.API.WorkflowsController` saves: the graph's rules and the
  # body whole before the plan limit, so a 422 never carries a limit.
  defp save(workflow, changes, conn, body) do
    under = body.attributes_under ++ [:workflow]

    changeset =
      workflow
      |> Workflows.change_workflow(changes)
      |> GraphRules.validate()

    with :ok <- refuse_invalid(changeset, under),
         :ok <- WorkflowUsageLimiter.limit_workflow_activation(changeset) do
      case Workflows.save_workflow(changeset, conn.assigns.current_resource) do
        {:error, %Changeset{} = changeset} ->
          {:error, Errors.problem(changeset, %{}, under: under)}

        result ->
          result
      end
    end
  end

  defp refuse_invalid(%Changeset{valid?: true}, _under), do: :ok

  defp refuse_invalid(changeset, under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}

  defp push_to_github(repo_connection, message) do
    case VersionControl.initiate_sync(repo_connection, message) do
      :ok ->
        :ok

      {:error, %Message{} = limit} ->
        {:error, :exceeds_limit, limit}

      {:error, _github_refused} ->
        {:error, Problem.new(:github_refused)}
    end
  end
end
