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
  Creates a workflow from YAML, for an editor. Only `/api/v3` routes to it.

  Takes `{"data": {"type": "workflows", "attributes": {"yaml": "..."}}}`, the
  YAML in the format `export_yaml/2` answers
  (`Lightning.Workflows.YamlFormat.Import` reads it). YAML that can't be read,
  or doesn't describe a workflow, is 422 `invalid` with one entry at
  `#/data/attributes/yaml` per reason, each saying where in the YAML. A
  workflow the YAML describes but the graph rules refuse is a 422 too, its
  entries pointing at the workflow's fields as `POST` on v2 does. Answers 201
  with the workflow and its triggers, jobs and edges.

      POST /api/v3/projects/a1b2c3d4-.../workflows/import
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
           Request.document(conn, "workflows", attributes: [:yaml]),
         :ok <- Errors.refuse(body.entries ++ yaml_type_entries(body)),
         {:ok, params} <- read_yaml(body.attributes["yaml"]),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             params
             |> remap_client_ids()
             |> Map.put("project_id", project.id)
           )
           |> save(conn.assigns.current_resource) do
      render_created(conn, workflow)
    end
  end

  defp yaml_type_entries(%{attributes: %{"yaml" => yaml}}) when is_binary(yaml),
    do: []

  defp yaml_type_entries(%{attributes: %{"yaml" => _other}}),
    do: [Errors.entry([:data, :attributes, :yaml], {"is invalid", code: :type})]

  defp yaml_type_entries(_body),
    do: [
      Errors.entry(
        [:data, :attributes, :yaml],
        {"can't be blank", code: :required}
      )
    ]

  defp read_yaml(yaml) do
    case Lightning.Workflows.YamlFormat.Import.parse(yaml) do
      {:ok, params} ->
        {:ok, params}

      {:error, reasons} ->
        Errors.refuse(
          for {path, message} <- reasons,
              do:
                Errors.entry(
                  [:data, :attributes, :yaml],
                  {yaml_location(path) <> String.replace(message, "%{", "% {"),
                   code: :invalid}
                )
        )
    end
  end

  defp yaml_location([]), do: ""

  defp yaml_location(path),
    do:
      Enum.map_join(path, fn
        index when is_integer(index) -> "[#{index}]"
        key -> ".#{key}"
      end)
      |> String.trim_leading(".")
      |> Kernel.<>(": ")

  @doc """
  Answers a workflow as YAML, for anyone who may see its project, a viewer
  included. Only `/api/v3` routes to it.

  Answers `{"data": {"type": "workflow-yaml", "id": <workflow id>,
  "attributes": {"yaml": "..."}}}`, in the format `import_yaml/2` takes.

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
         {:ok, yaml} <-
           Lightning.Workflows.YamlFormat.V2.serialize_workflow(workflow) do
      render(conn, "yaml.json", workflow: workflow, yaml: yaml)
    end
  end

  @doc """
  Copies a workflow within its project, for an editor. Only `/api/v3` routes
  to it.

  The copy gets new ids for itself and every job, trigger and edge, the same
  jobs, edges and layout, and its triggers turned off, so it runs nothing until
  someone turns one on. Each webhook trigger gets its own new URL. The body is
  optional: `{"data": {"type": "workflows", "attributes": {"name": "..."}}}`;
  without a name the copy is named after the original with ` (copy)` added.
  Answers 201 with the copy.

      POST /api/v3/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../copies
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
         {:ok, attributes, under} <- copy_body(conn),
         name = attributes["name"] || workflow.name <> " (copy)",
         {:ok, copy} <-
           %Workflow{}
           |> Workflow.changeset(
             workflow
             |> copy_params()
             |> Map.merge(%{"name" => name, "project_id" => workflow.project_id})
           )
           |> save(conn.assigns.current_resource)
           |> under_attributes(under) do
      render_created(conn, copy)
    end
  end

  # The body is optional; when one is sent it is a document.
  defp copy_body(%{body_params: body}) when body == %{}, do: {:ok, %{}, []}

  defp copy_body(conn) do
    with {:ok, body} <- Request.document(conn, "workflows", attributes: [:name]),
         :ok <- Errors.refuse(body.entries),
         do: {:ok, body.attributes, body.attributes_under}
  end

  defp under_attributes({:error, %Changeset{} = changeset}, under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}

  defp under_attributes(result, _under), do: result

  # The stored workflow as create params: every job, trigger and edge with a
  # new id, triggers off and without a custom path, and positions moved onto
  # the new ids.
  defp copy_params(workflow) do
    params =
      workflow
      |> WorkflowsJSON.workflow()
      |> Jason.encode!()
      |> Jason.decode!()
      |> Map.take([
        "concurrency",
        "enable_job_logs",
        "positions",
        "jobs",
        "triggers",
        "edges"
      ])

    params =
      Map.update(params, "triggers", [], fn triggers ->
        Enum.map(triggers, fn trigger ->
          trigger
          |> Map.take(
            ~w(id type cron_expression cron_cursor_job_id webhook_reply comment kafka_configuration)
          )
          |> Map.put("enabled", false)
        end)
      end)
      |> Map.update("jobs", [], fn jobs ->
        Enum.map(jobs, &Map.take(&1, ~w(id name body adaptor)))
      end)
      |> Map.update("edges", [], fn edges ->
        Enum.map(edges, fn edge ->
          edge
          |> Map.take(
            ~w(source_job_id source_trigger_id target_job_id condition_type condition_expression condition_label enabled)
          )
          |> Map.put("id", Ecto.UUID.generate())
        end)
      end)

    ids =
      for key <- ["jobs", "triggers"],
          item <- params[key],
          into: %{},
          do: {item["id"], Ecto.UUID.generate()}

    params
    |> Map.update(
      "jobs",
      [],
      &Enum.map(&1, fn job -> %{job | "id" => ids[job["id"]]} end)
    )
    |> Map.update("triggers", [], fn triggers ->
      Enum.map(triggers, fn trigger ->
        trigger
        |> Map.put("id", ids[trigger["id"]])
        |> Map.update("cron_cursor_job_id", nil, &Map.get(ids, &1, &1))
      end)
    end)
    |> Map.update(
      "edges",
      [],
      &Enum.map(&1, fn edge -> remap_edge(edge, ids) end)
    )
    |> Map.update("positions", nil, fn
      positions when is_map(positions) ->
        Map.new(positions, fn {id, position} ->
          {Map.get(ids, id, id), position}
        end)

      other ->
        other
    end)
  end

  @doc """
  Saves a workflow and pushes the project to its connected GitHub repo, for an
  editor. Only `/api/v3` routes to it.

  Takes `{"data": {"type": "github-syncs", "attributes": {"commit_message":
  "...", "workflow": {...}}}}`. `commit_message` is required. `workflow` is
  optional: changes to save first, in the shape v2's `PATCH` on the workflow
  takes (`name`, `jobs`, `triggers`, `edges`, ...). Without it the workflow as
  saved is pushed.

  Refusals after permission, in order: a workflow open in the editor, when
  there are changes to save, is 409 `being_edited`; an instance without GitHub
  is 501 `not_implemented`; a project with no repo connection is 409
  `not_connected`; a refused body is 422; a sync the plan refuses is 402; a
  sync GitHub refuses is 502 `github_sync_failed`, with the changes already
  saved. Answers 202 with the saved workflow: GitHub commits it from the
  Action the sync starts.

      POST /api/v3/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../github_syncs
  """
  @spec github_sync(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def github_sync(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :initiate_github_sync},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         {:ok, body} <-
           Request.document(conn, "github-syncs",
             attributes: [:commit_message, :workflow]
           ),
         changes = body.attributes["workflow"],
         :ok <- if(changes, do: refuse_being_edited(workflow), else: :ok),
         :ok <- github_enabled(),
         {:ok, repo_connection} <- repo_connection(workflow.project_id),
         :ok <- Errors.refuse(body.entries ++ sync_body_entries(body)),
         {:ok, workflow} <- save_changes(workflow, changes, conn, body),
         :ok <-
           push_to_github(repo_connection, body.attributes["commit_message"]) do
      conn
      |> put_status(:accepted)
      |> render("show.json", workflow: workflow, conn: conn)
    end
  end

  defp github_enabled do
    if Lightning.VersionControl.github_enabled?(),
      do: :ok,
      else: {:error, Problem.new(:not_implemented)}
  end

  defp repo_connection(project_id) do
    case Lightning.VersionControl.get_repo_connection_for_project(project_id) do
      nil -> {:error, Problem.new(:not_connected)}
      repo_connection -> {:ok, repo_connection}
    end
  end

  defp sync_body_entries(%{attributes: attributes}) do
    message_entries =
      case attributes["commit_message"] do
        message when is_binary(message) and message != "" ->
          []

        nil ->
          [
            Errors.entry(
              [:data, :attributes, :commit_message],
              {"can't be blank", code: :required}
            )
          ]

        _other ->
          [
            Errors.entry(
              [:data, :attributes, :commit_message],
              {"is invalid", code: :type}
            )
          ]
      end

    workflow_entries =
      case attributes["workflow"] do
        nil ->
          []

        changes when is_map(changes) ->
          []

        _other ->
          [
            Errors.entry(
              [:data, :attributes, :workflow],
              {"is invalid", code: :type}
            )
          ]
      end

    message_entries ++ workflow_entries
  end

  defp save_changes(workflow, nil, _conn, _body), do: {:ok, workflow}

  defp save_changes(workflow, changes, conn, body) do
    workflow
    |> Workflows.change_workflow(changes)
    |> save(conn.assigns.current_resource)
    |> under_attributes(body.attributes_under ++ [:workflow])
  end

  defp push_to_github(repo_connection, message) do
    case Lightning.VersionControl.initiate_sync(repo_connection, message) do
      :ok ->
        :ok

      {:error, %Lightning.Extensions.Message{} = message} ->
        {:error, :github_sync, message}

      {:error, _github} ->
        {:error, Problem.new(:github_sync_failed)}
    end
  end

  defp render_created(conn, workflow) do
    conn
    |> put_status(:created)
    |> render("show.json", workflow: workflow, conn: conn)
  end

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
