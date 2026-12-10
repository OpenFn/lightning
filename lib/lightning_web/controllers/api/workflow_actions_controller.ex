defmodule LightningWeb.API.WorkflowActionsController do
  @moduledoc """
  What a person does to a whole workflow beyond reading and editing it, on
  `/api/v3` only:

      POST /api/v3/projects/:project_id/workflows/import     (editor)
      GET  /api/v3/projects/:project_id/workflows/:id/yaml   (viewer)
      POST /api/v3/projects/:project_id/workflows/:id/copy   (editor)
      POST /api/v3/projects/:project_id/workflows/:id/sync   (editor)

  `import` creates a workflow from v2 workflow YAML
  (`Lightning.Workflows.YamlFormat.V2`), sent as the `yaml` attribute of a
  `workflows` resource document. YAML that can't be read is a 422 `invalid`
  with one entry at the `yaml` attribute saying why.

  `yaml` answers the workflow in that format, as the `yaml` attribute of a
  `workflow-yaml` resource.

  `copy` creates a copy of the workflow in the same project, its triggers
  disabled, named by the optional `name` attribute or after the original.

  `sync` saves the attributes the document sends (`name`, `jobs`, `triggers`,
  `edges`, as `PATCH /api/projects/:project_id/workflows/:id` reads them) and
  pushes the project to its GitHub repo with `meta.commit_message`. A project
  with no repo connection is 409 `not_connected`, before anything is saved.

  Each creating action answers 201, the others 200, with the workflow as
  `LightningWeb.API.V3.WorkflowJSON.workflow/2` builds it.
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.VersionControl
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Portability
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias Lightning.Workflows.YamlFormat.V2
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.WorkflowActionsJSON

  @access {:project_users, :access_project}
  @create {:project_users, :create_workflow}
  @edit {:project_users, :edit_workflow}

  plug AuthorizeAction, @access when action == :export
  plug AuthorizeAction, @create when action in [:import, :copy]
  plug AuthorizeAction, @edit when action == :save_and_sync

  @graph [:edges, :jobs, :triggers]

  @spec import(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def import(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @create
           ),
         {:ok, body} <- Request.document(conn, "workflows", attributes: [:yaml]),
         {:ok, attrs} <- read_yaml(body),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(Map.put(attrs, "project_id", project.id))
           |> save(conn.assigns.current_resource) do
      created(conn, workflow)
    end
  end

  @spec export(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def export(conn, _params) do
    with {:ok, workflow} <- in_project(conn, @access),
         {:ok, yaml} <- V2.serialize_workflow(workflow) do
      render(conn, :yaml, workflow: workflow, yaml: yaml)
    end
  end

  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    with {:ok, workflow} <- in_project(conn, @create),
         {:ok, body} <- Request.document(conn, "workflows", attributes: [:name]),
         :ok <- Errors.refuse(body.entries) do
      name =
        body.attributes["name"] ||
          Workflows.unique_workflow_name(
            workflow.name <> " (copy)",
            workflow.project_id
          )

      attrs =
        workflow
        |> Portability.copy_attrs(name)
        |> Map.put("project_id", workflow.project_id)

      with {:ok, copy} <-
             %Workflow{}
             |> Workflow.changeset(attrs)
             |> save(conn.assigns.current_resource) do
        created(conn, copy)
      end
    end
  end

  @spec save_and_sync(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def save_and_sync(conn, _params) do
    with {:ok, workflow} <- in_project(conn, @edit),
         :ok <- refuse_being_edited(workflow),
         :ok <- refuse_unconnected(workflow.project_id),
         {:ok, body} <-
           Request.document(conn, "workflows",
             id: workflow.id,
             attributes: [:name, :jobs, :triggers, :edges],
             meta: [:commit_message]
           ),
         :ok <- Errors.refuse(body.entries ++ commit_message_entries(body)),
         {:ok, saved} <-
           workflow
           |> Workflows.change_workflow(body.attributes)
           |> save(conn.assigns.current_resource),
         :ok <-
           VersionControl.push_project(
             saved.project_id,
             body.meta["commit_message"]
           ) do
      render(conn, :show, workflow: saved)
    end
  end

  defp in_project(conn, permission) do
    Target.in_project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      permission,
      Request.param(conn, "id"),
      &Workflows.get_workflow_for_project(&1, &2, include: @graph)
    )
  end

  defp read_yaml(%{attributes: attributes, entries: entries}) do
    case attributes["yaml"] do
      yaml when is_binary(yaml) ->
        case Portability.from_yaml(yaml) do
          {:ok, attrs} ->
            with :ok <- Errors.refuse(entries), do: {:ok, attrs}

          {:error, reason} ->
            Errors.refuse(entries ++ [yaml_entry({reason, code: :invalid})])
        end

      nil ->
        Errors.refuse(
          entries ++ [yaml_entry({"can't be blank", code: :required})]
        )

      _other ->
        Errors.refuse(entries ++ [yaml_entry({"is invalid", code: :type})])
    end
  end

  defp yaml_entry(error), do: Errors.entry([:data, :attributes, :yaml], error)

  defp commit_message_entries(%{meta: meta}) do
    case meta["commit_message"] do
      message when is_binary(message) and message != "" ->
        []

      _blank ->
        [
          Errors.entry(
            [:meta, :commit_message],
            {"can't be blank", code: :required}
          )
        ]
    end
  end

  defp refuse_being_edited(workflow) do
    if Presence.has_any_presence?(workflow),
      do: {:error, :being_edited},
      else: :ok
  end

  defp refuse_unconnected(project_id) do
    if VersionControl.get_repo_connection_for_project(project_id),
      do: :ok,
      else: {:error, :not_connected}
  end

  defp created(conn, workflow) do
    conn
    |> put_status(:created)
    |> put_resp_header(
      "location",
      ~p"/api/projects/#{workflow.project_id}/workflows/#{workflow.id}"
    )
    |> render(:show, workflow: workflow)
  end

  # The body is checked whole before the plan limit, as the workflows routes
  # do, so a 422 never carries a limit and a 402 never carries a field error.
  defp save(changeset, user) do
    changeset = GraphRules.validate(changeset)

    with :ok <- refuse_invalid(changeset),
         :ok <- WorkflowUsageLimiter.limit_workflow_activation(changeset),
         {:ok, workflow} <- Workflows.save_workflow(changeset, user) do
      Workflows.get_workflow_for_project(workflow.project_id, workflow.id,
        include: @graph
      )
    end
  end

  defp refuse_invalid(%Changeset{valid?: true}), do: :ok
  defp refuse_invalid(changeset), do: {:error, changeset}
end
