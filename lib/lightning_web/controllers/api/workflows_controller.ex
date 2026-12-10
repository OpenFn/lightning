defmodule LightningWeb.API.WorkflowsController do
  @moduledoc """
  API controller for workflow management.

  Handles CRUD operations for workflows, including their jobs, triggers, and edges.
  Workflows are directed acyclic graphs (DAGs) that define data processing pipelines.

  ## Workflow Structure

  A workflow consists of:
  - Jobs: JavaScript execution units with adaptors
  - Triggers: Initiation methods (Webhook, Cron)
  - Edges: Connections between triggers/jobs with conditions

  ## Validation Rules

  The rules in `Lightning.Workflows.GraphRules`: every job and trigger carries
  an id, the edges form no cycle, one enabled edge leaves the one enabled
  trigger, and an update removes no trigger. On create, the ids of jobs and
  triggers are the client's own and are replaced with new UUIDs. A workflow open
  in the editor can't be updated.

  Errors are problem documents (`LightningWeb.API.FallbackController`), checked
  in this order: the token's scope, the caller's standing and role, the
  workflow being open in the editor, the body, then the plan limit.

  ## Examples

      GET /api/workflows
      GET /api/workflows?project_id=a1b2c3d4-...
      GET /api/workflows/a1b2c3d4-...
      POST /api/projects/a1b2c3d4-.../workflows
      PATCH /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-...

  ## Sample curl requests

  List all workflows:

  ```bash
  curl http://localhost:4000/api/workflows \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Get a single workflow:

  ```bash
  curl http://localhost:4000/api/workflows/$WORKFLOW_ID \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Filter by project:

  ```bash
  curl "http://localhost:4000/api/workflows?project_id=$PROJECT_ID" \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Nested route — workflows for a specific project:

  ```bash
  curl http://localhost:4000/api/projects/$PROJECT_ID/workflows \\
    -H "Authorization: Bearer $TOKEN"
  ```

  Create a workflow:

  ```bash
  curl -X POST http://localhost:4000/api/projects/$PROJECT_ID/workflows \\
    -H "Authorization: Bearer $TOKEN" \\
    -H "Content-Type: application/json" \\
    -d '{"name":"My Workflow","jobs":[...],"triggers":[...],"edges":[...]}'
  ```

  Update a workflow:

  ```bash
  curl -X PATCH http://localhost:4000/api/projects/$PROJECT_ID/workflows/$WORKFLOW_ID \\
    -H "Authorization: Bearer $TOKEN" \\
    -H "Content-Type: application/json" \\
    -d '{"name":"Updated Name"}'
  ```
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias Lightning.VersionControl
  alias Lightning.Workflows.YamlFormat
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.API.WorkflowsJSON

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view. Only the project's list renders through a view; v2's other
  # actions answer with `json/2` and `WorkflowsJSON.workflow/1`.
  plug Version, v3: LightningWeb.API.V3.WorkflowJSON

  @access_project {:project_users, :access_project}

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @doc """
  Lists workflows.

  With `project_id`, in the path or the query, lists that project's workflows,
  deleted ones left out, by name; a project the caller can't see answers 403
  `forbidden`. `LightningWeb.API.Filters.workflows/1` reads the request as its
  version does: v2 lists every workflow with its jobs, triggers and edges; v3
  lists a page (`page`, `page_size`) and includes only what `include` names
  (`triggers`, `jobs`, `edges`).

  Without `project_id`, v2 only, lists the workflows of every project the
  caller can access.

  ## Examples

      GET /api/workflows
      GET /api/workflows?project_id=a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d/workflows
      GET /api/v3/projects/a1b2c3d4-.../workflows?include=triggers,jobs
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, %{"project_id" => _}) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project
           ),
         {:ok, %{page: page, include: include, filters: filters}} <-
           conn
           |> Filters.workflows()
           |> Errors.refuse_parameters() do
      render(conn, "index.json",
        page:
          Workflows.paginate_project_workflows(project.id, page,
            include: include
          ),
        include: include,
        filters: filters,
        conn: conn
      )
    end
  end

  def index(conn, _params) do
    list =
      Workflows.list_workflows_for(conn.assigns.scope,
        include: [:edges, :jobs, :triggers]
      )

    json(conn, %{workflows: Enum.map(list, &WorkflowsJSON.workflow/1)})
  end

  @doc """
  Creates a workflow in the path's project, with its jobs, triggers and edges.

  Edges name jobs and triggers by the ids the request gives them, which are
  replaced with new UUIDs. A refused body answers one 422 with every error in
  it, and the plan limit on enabled triggers is checked only once the body is
  valid (402 `exceeds_limit`).

  ## Examples

      POST /api/projects/a1b2c3d4-.../workflows
      {
        "name": "Data Processing Pipeline",
        "jobs": [
          {"id": "extract", "name": "Extract Data", "body": "fn(state => state)"}
        ],
        "triggers": [{"id": "webhook", "type": "webhook", "enabled": true}],
        "edges": [
          {
            "source_trigger_id": "webhook",
            "target_job_id": "extract",
            "condition_type": "always"
          }
        ]
      }
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    body = conn.body_params

    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow}
           ),
         :ok <- Request.check_object(body),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             body
             |> remap_client_ids()
             |> Map.put("project_id", project.id)
           )
           |> Request.validate_matches_path(body, :project_id, project.id)
           |> save(conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> json(%{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  @doc """
  Shows a workflow, with its jobs, triggers and edges.

  On `/api/workflows/:id`, `LightningWeb.API.Target.in_project_of/5` decides
  who learns that an id names no workflow. On the nested route the path's
  project is checked first, and a workflow outside it is 404 `not_found`. A
  deleted workflow is 404 to a caller who can see its project.

  ## Examples

      GET /api/workflows/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-...
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(%{path_params: %{"project_id" => _}} = conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project,
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ) do
      json(conn, %{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  def show(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             @access_project,
             &Workflows.get_project_id/1,
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ) do
      json(conn, %{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  @doc """
  Updates a workflow's fields, jobs, triggers and edges.

  A list the body sends replaces the stored one; triggers may be edited or added
  but not removed. A workflow open in the editor answers 409 `being_edited`,
  before the body is read.

  ## Examples

      PATCH /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-...
      {"name": "Updated Pipeline Name"}
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params

    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         :ok <- refuse_being_edited(workflow),
         :ok <- Request.check_object(body),
         {:ok, workflow} <-
           workflow
           |> Workflows.change_workflow(body)
           |> Request.validate_matches_path(
             body,
             :project_id,
             workflow.project_id
           )
           |> Request.validate_matches_path(body, :id, workflow.id)
           |> save(conn.assigns.current_resource) do
      json(conn, %{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  @doc """
  Exports a workflow as v2 YAML, the format the CLI reads. Anyone who can see
  the project may. Only `/api/v3` routes to it.

  Answers `{"data": {"type": "workflow-yaml", "id": <workflow id>,
  "attributes": {"yaml": "..."}}}`.

      GET /api/v3/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../yaml
  """
  @spec export_yaml(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def export_yaml(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project,
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         {:ok, yaml} <- serialize(workflow) do
      render(conn, "yaml.json", workflow: workflow, yaml: yaml)
    end
  end

  defp serialize(workflow) do
    case YamlFormat.V2.serialize_workflow(workflow) do
      {:ok, yaml} ->
        {:ok, yaml}

      {:error, message} when is_binary(message) ->
        {:error, Problem.new(:export_conflict)}

      {:error, reason} ->
        raise "workflow export failed: #{inspect(reason)}"
    end
  end

  @doc """
  Creates a workflow in the path's project from v2 YAML, as
  `export_yaml/2` writes it. Editors may. Only `/api/v3` routes to it.

  The body is `{"data": {"type": "workflow-yaml", "attributes": {"yaml":
  "..."}}}`. YAML that can't be read as a workflow answers 422 `invalid` with
  one entry at the `yaml` attribute, whose detail says what is wrong; the
  workflow's own errors answer as `create/2` answers them. Answers 201 with the
  new workflow.
  """
  @spec import_yaml(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def import_yaml(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow}
           ),
         {:ok, body} <-
           Request.document(conn, "workflow-yaml", attributes: [:yaml]),
         :ok <- Errors.refuse(body.entries),
         {:ok, attrs} <- read_yaml(body.attributes["yaml"], body),
         {:ok, workflow} <- create_from(attrs, project, conn) do
      conn |> put_status(:created) |> render("show.json", workflow: workflow)
    end
  end

  defp read_yaml(yaml, body) when is_binary(yaml) do
    case YamlFormat.Import.to_attrs(yaml) do
      {:ok, attrs} ->
        {:ok, attrs}

      {:error, reason} ->
        Errors.refuse([
          Errors.entry(
            body.attributes_under ++ [:yaml],
            {"the YAML " <> reason, code: :invalid}
          )
        ])
    end
  end

  defp read_yaml(_missing, body),
    do:
      Errors.refuse([
        Errors.entry(
          body.attributes_under ++ [:yaml],
          {"can't be blank", code: :required}
        )
      ])

  @doc """
  Copies a workflow into the same project, with its jobs, triggers and edges,
  under new ids. Editors may. Only `/api/v3` routes to it.

  The body is optional: `{"data": {"type": "workflows", "attributes":
  {"name": "..."}}}`. Without a name the copy is named after the original,
  with ` (copy)` after it. The copy's triggers are all off, so it doesn't run
  beside the original until someone turns them on, and its webhook triggers
  get new URLs. Answers 201 with the copy.
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         {:ok, body} <- copy_body(conn),
         :ok <- Errors.refuse(body.entries) do
      name = body.attributes["name"] || workflow.name <> " (copy)"

      with {:ok, copy} <-
             create_from(
               copy_attrs(workflow, name),
               %{id: workflow.project_id},
               conn
             ) do
        conn |> put_status(:created) |> render("show.json", workflow: copy)
      end
    end
  end

  defp copy_body(%{body_params: body}) when map_size(body) == 0,
    do: {:ok, %{attributes: %{}, entries: []}}

  defp copy_body(conn),
    do: Request.document(conn, "workflows", attributes: [:name])

  defp copy_attrs(workflow, name) do
    %{
      "name" => name,
      "jobs" =>
        Enum.map(workflow.jobs, fn job ->
          %{
            "id" => job.id,
            "name" => job.name,
            "adaptor" => job.adaptor,
            "body" => job.body,
            "project_credential_id" => job.project_credential_id,
            "keychain_credential_id" => job.keychain_credential_id
          }
        end),
      "triggers" =>
        Enum.map(workflow.triggers, fn trigger ->
          %{
            "id" => trigger.id,
            "type" => to_string(trigger.type),
            "enabled" => false,
            "cron_expression" => trigger.cron_expression,
            "webhook_reply" => trigger.webhook_reply,
            "comment" => trigger.comment
          }
        end),
      "edges" =>
        Enum.map(workflow.edges, fn edge ->
          %{
            "source_job_id" => edge.source_job_id,
            "source_trigger_id" => edge.source_trigger_id,
            "target_job_id" => edge.target_job_id,
            "condition_type" => edge.condition_type,
            "condition_expression" => edge.condition_expression,
            "condition_label" => edge.condition_label,
            "enabled" => edge.enabled
          }
        end)
    }
  end

  # Ids in `attrs` are the client's (or the original's) and are replaced with
  # new UUIDs, as on `create/2`.
  defp create_from(attrs, project, conn) do
    %Workflow{}
    |> Workflow.changeset(
      attrs
      |> remap_client_ids()
      |> Map.put("project_id", project.id)
    )
    |> save(conn.assigns.current_resource)
  end

  @doc """
  Saves a workflow and pushes its project to the GitHub repo the project is
  connected to, as the editor's "save and sync" does. Editors may. Only
  `/api/v3` routes to it.

  The body is `{"data": {"type": "workflows", "attributes": {...}}, "meta":
  {"commit_message": "..."}}`. The attributes are optional and change the
  workflow as `update/2` does (`name`, `jobs`, `triggers`, `edges`); without
  them the workflow is pushed as it is saved. `commit_message` is required. A
  project with no GitHub connection is a 422 `not_supported` entry at `#/data`,
  checked before anything is saved.

  Answers 200 with the saved workflow and, in `meta.github_sync`, `started`
  when GitHub accepted the sync, or `failed` when it didn't: the workflow is
  saved either way.
  """
  @spec push(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def push(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         :ok <- refuse_being_edited(workflow),
         {:ok, body} <-
           Request.document(conn, "workflows",
             id: workflow.id,
             attributes: [:name, :jobs, :triggers, :edges],
             meta: [:commit_message]
           ),
         message = body.meta["commit_message"],
         connection =
           VersionControl.get_repo_connection_for_project(workflow.project_id),
         :ok <-
           Errors.refuse(body.entries ++ push_entries(body, message, connection)),
         {:ok, workflow} <-
           workflow
           |> Workflows.change_workflow(body.attributes)
           |> save(conn.assigns.current_resource)
           |> under(body.attributes_under) do
      sync =
        case VersionControl.initiate_sync(connection, message) do
          :ok -> "started"
          _failed -> "failed"
        end

      render(conn, "pushed.json", workflow: workflow, github_sync: sync)
    end
  end

  defp push_entries(body, message, connection) do
    message_entries =
      if is_binary(message) and String.trim(message) != "",
        do: [],
        else: [
          Errors.entry(
            body.meta_under ++ [:commit_message],
            {"can't be blank", code: :required}
          )
        ]

    connection_entries =
      if connection,
        do: [],
        else: [
          Errors.entry(
            [:data],
            {"the project is not connected to GitHub", code: :not_supported}
          )
        ]

    message_entries ++ connection_entries
  end

  defp under({:error, %Changeset{} = changeset}, at),
    do: {:error, Errors.problem(changeset, %{}, under: at)}

  defp under(result, _at), do: result

  defp refuse_being_edited(workflow) do
    if Presence.has_any_presence?(workflow),
      do: {:error, :being_edited},
      else: :ok
  end

  # The body is checked whole before the plan limit, so a 422 never
  # carries a limit and a 402 never carries a field error.
  defp save(changeset, user) do
    changeset = GraphRules.validate(changeset)

    with :ok <- refuse_invalid(changeset),
         :ok <- WorkflowUsageLimiter.limit_workflow_activation(changeset) do
      Workflows.save_workflow(changeset, user)
    end
  end

  defp refuse_invalid(%Changeset{valid?: true}), do: :ok
  defp refuse_invalid(changeset), do: {:error, changeset}

  # On create, jobs and triggers carry ids of the client's choosing, which the
  # edges refer to. Each becomes a new UUID; an edge naming an id no job or
  # trigger carries keeps it, so the changeset reports it where it was sent.
  defp remap_client_ids(body) do
    {body, ids} = remap_ids(body, "jobs", %{})
    {body, ids} = remap_ids(body, "triggers", ids)

    case body do
      %{"edges" => edges} when is_list(edges) ->
        Map.put(body, "edges", Enum.map(edges, &remap_edge(&1, ids)))

      _no_edges ->
        body
    end
  end

  defp remap_ids(body, key, ids) do
    case body do
      %{^key => items} when is_list(items) ->
        {items, ids} = Enum.map_reduce(items, ids, &remap_id/2)
        {Map.put(body, key, items), ids}

      _no_list ->
        {body, ids}
    end
  end

  defp remap_id(%{"id" => client_id} = item, ids) when not is_nil(client_id) do
    id = Ecto.UUID.generate()
    {Map.put(item, "id", id), Map.put(ids, client_id, id)}
  end

  defp remap_id(item, ids), do: {item, ids}

  defp remap_edge(%{} = edge, ids) do
    Map.new(edge, fn
      {key, value}
      when key in ["source_job_id", "source_trigger_id", "target_job_id"] ->
        {key, Map.get(ids, value, value)}

      pair ->
        pair
    end)
  end

  defp remap_edge(edge, _ids), do: edge
end
