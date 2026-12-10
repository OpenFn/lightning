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
  alias Lightning.Workflows.Snapshot
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias Lightning.Workflows.YamlFormat.V2
  alias Lightning.Workflows.YamlFormat.V2Import
  alias Lightning.WorkflowTemplates
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Problem
  alias LightningWeb.API.WorkflowTemplatesJSON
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
         {:ok, attrs} <- expand_source(body, project.id),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             attrs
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
  Marks a workflow deleted. Its triggers are disabled and unbound at once; its
  history stays. A workflow open in the editor answers 409 `being_edited`.

  ## Examples

      DELETE /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-...
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :delete_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project/2
           ),
         :ok <- refuse_being_edited(workflow),
         {:ok, _changes} <-
           Workflows.mark_for_deletion(
             workflow,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  @doc """
  Copies a workflow into a new one in the same project: the same jobs,
  triggers and edges under new ids, every trigger off and without a custom
  path. `name` is optional; without it the copy is named after the original.

  ## Examples

      POST /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../copies
      {"name": "Pipeline v2"}
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    body = conn.body_params

    with {:ok, original} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         :ok <- Request.check_object(body),
         :ok <- refuse_unknown_keys(body, ["name"]),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             original
             |> copy_attrs(body["name"])
             |> remap_client_ids()
           )
           |> save(conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> json(%{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  @doc """
  Exports a workflow as v2 YAML, the format `POST` takes as `yaml`.

  ## Examples

      GET /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../yaml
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
      conn
      |> put_resp_content_type("text/yaml")
      |> send_resp(200, yaml)
    end
  end

  @doc """
  Lists a workflow's snapshots, newest first, paged.

  ## Examples

      GET /api/workflows/e5f6a7b8-.../snapshots?page=2
  """
  @spec snapshots(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def snapshots(conn, params) do
    with {:ok, workflow} <- top_level_workflow(conn, @access_project) do
      page = Snapshot.paginate_for(workflow.id, Filters.page(params))

      json(conn, %{
        data:
          Enum.map(page.entries, fn snapshot ->
            %{
              id: snapshot.id,
              lock_version: snapshot.lock_version,
              inserted_at: snapshot.inserted_at,
              latest: snapshot.lock_version == workflow.lock_version
            }
          end),
        links: Helpers.pagination_links(conn, page, %{})
      })
    end
  end

  @doc """
  Shows one of a workflow's snapshots: the workflow as it was. A snapshot
  can't be changed.

  ## Examples

      GET /api/workflows/e5f6a7b8-.../snapshots/c9d0e1f2-...
  """
  @spec snapshot(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def snapshot(conn, _params) do
    with {:ok, workflow} <- top_level_workflow(conn, @access_project),
         {:ok, snapshot_id} <- Request.id(Request.param(conn, "snapshot_id")),
         {:ok, snapshot} <- Snapshot.get_for_workflow(workflow.id, snapshot_id) do
      json(conn, %{snapshot: WorkflowsJSON.snapshot(snapshot, workflow)})
    end
  end

  @doc """
  Publishes a workflow as a template, as it is now. Only a support user who
  can open the workflow's project may, project owners refused. Answers 201
  when the template is new, 200 when it replaced the workflow's template.

  ## Examples

      PUT /api/workflows/e5f6a7b8-.../template
      {"name": "DHIS2 to FHIR", "description": "...", "tags": ["dhis2"]}
  """
  @spec publish_template(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def publish_template(conn, _params) do
    body = conn.body_params

    with {:ok, workflow} <-
           top_level_workflow(conn, {:project_users, :publish_template}),
         :ok <- Request.check_object(body),
         :ok <- refuse_unknown_keys(body, ["name", "description", "tags"]),
         {:ok, code} <- serialize(workflow),
         {:ok, outcome, template} <-
           WorkflowTemplates.publish(
             workflow,
             body
             |> Map.take(["name", "description", "tags"])
             |> Map.put("code", code)
             |> Map.put("positions", workflow.positions)
           ) do
      conn
      |> put_status(if outcome == :created, do: :created, else: :ok)
      |> json(%{template: WorkflowTemplatesJSON.template(template)})
    end
  end

  defp top_level_workflow(conn, permission) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Workflows.get_project_id/1,
      &Workflows.get_workflow_for_project(&1, &2,
        include: [:edges, :jobs, :triggers]
      )
    )
  end

  defp serialize(workflow) do
    case V2.serialize_workflow(workflow) do
      {:ok, yaml} -> {:ok, yaml}
      {:error, _reason} -> {:error, Problem.new(:internal)}
    end
  end

  defp refuse_unknown_keys(body, accepted) do
    body
    |> Map.keys()
    |> Enum.reject(&(&1 in accepted))
    |> Enum.map(
      &Errors.entry(
        [&1],
        {"is not a key this route accepts", code: :unknown_key}
      )
    )
    |> Errors.refuse()
  end

  # A create body describes its workflow in one of three ways: `jobs`,
  # `triggers` and `edges` as JSON, `yaml` (v2 YAML), or `template_id`. A
  # body's `name` overrides the YAML's or the template's.
  @graph_keys ["jobs", "triggers", "edges"]

  defp expand_source(body, project_id) do
    sources =
      Enum.filter(["yaml", "template_id"], &Map.has_key?(body, &1))

    graph? = Enum.any?(@graph_keys, &Map.has_key?(body, &1))

    case {sources, graph?} do
      {[], _graph?} ->
        {:ok, body}

      {[source], false} ->
        with {:ok, attrs} <- read_source(source, body[source], project_id) do
          {:ok,
           body
           |> Map.drop(["yaml", "template_id"])
           |> then(&Map.merge(attrs, &1))}
        end

      {sources, _graph?} ->
        sources
        |> Enum.map(
          &Errors.entry(
            [&1],
            {"can't be sent with jobs, triggers, edges, yaml or template_id",
             code: :exclusive}
          )
        )
        |> Errors.refuse()
    end
  end

  defp read_source("yaml", yaml, _project_id) when is_binary(yaml) do
    case V2Import.to_workflow_attrs(yaml) do
      {:ok, attrs} ->
        {:ok, attrs}

      {:error, problems} ->
        problems
        |> Enum.map(fn {location, message, code} ->
          detail =
            case location do
              [] -> message
              _ -> Enum.join(location, ".") <> " " <> message
            end

          Errors.entry(["yaml"], {detail, code: code})
        end)
        |> Errors.refuse()
    end
  end

  defp read_source("yaml", _yaml, _project_id),
    do:
      Errors.refuse([Errors.entry(["yaml"], {"must be a string", code: :type})])

  defp read_source("template_id", id, project_id) do
    with {:ok, template} <- fetch_template(id),
         {:ok, attrs} <- read_source("yaml", template.code, project_id) do
      {:ok,
       Map.put(
         attrs,
         "name",
         Workflows.unique_workflow_name(template.name, project_id)
       )}
    else
      {:error, :not_found} ->
        Errors.refuse([Errors.entry(["template_id"], Errors.not_visible())])

      refused ->
        refused
    end
  end

  defp fetch_template(id) when is_binary(id) do
    if Lightning.Validators.valid_uuid?(id),
      do: WorkflowTemplates.fetch_template(id),
      else: {:error, :not_found}
  end

  defp fetch_template(_id), do: {:error, :not_found}

  defp copy_attrs(original, name) do
    %{
      "name" =>
        name ||
          Workflows.unique_workflow_name(
            original.name <> " (copy)",
            original.project_id
          ),
      "project_id" => original.project_id,
      "concurrency" => original.concurrency,
      "enable_job_logs" => original.enable_job_logs,
      "jobs" =>
        Enum.map(
          original.jobs,
          &stringify(
            Map.take(&1, [
              :id,
              :name,
              :body,
              :adaptor,
              :project_credential_id,
              :keychain_credential_id
            ])
          )
        ),
      "triggers" =>
        Enum.map(original.triggers, fn trigger ->
          trigger
          |> Map.take([
            :id,
            :type,
            :comment,
            :cron_expression,
            :cron_cursor_job_id,
            :webhook_reply
          ])
          |> Map.put(:enabled, false)
          |> Map.put(
            :webhook_response_config,
            trigger.webhook_response_config &&
              Map.take(trigger.webhook_response_config, [
                :success_code,
                :error_code
              ])
          )
          |> stringify()
        end),
      "edges" =>
        Enum.map(
          original.edges,
          &stringify(
            Map.take(&1, [
              :source_job_id,
              :source_trigger_id,
              :target_job_id,
              :condition_type,
              :condition_expression,
              :condition_label,
              :enabled
            ])
          )
        )
    }
  end

  defp stringify(map),
    do:
      Map.new(map, fn
        {key, value}
        when is_atom(value) and not is_boolean(value) and not is_nil(value) ->
          {Atom.to_string(key), Atom.to_string(value)}

        {key, value} ->
          {Atom.to_string(key), value}
      end)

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

    body =
      case body do
        %{"triggers" => triggers} when is_list(triggers) ->
          Map.put(body, "triggers", Enum.map(triggers, &remap_cursor(&1, ids)))

        _no_triggers ->
          body
      end

    case body do
      %{"edges" => edges} when is_list(edges) ->
        Map.put(body, "edges", Enum.map(edges, &remap_edge(&1, ids)))

      _no_edges ->
        body
    end
  end

  defp remap_cursor(%{"cron_cursor_job_id" => job_id} = trigger, ids)
       when is_map_key(ids, job_id),
       do: Map.put(trigger, "cron_cursor_job_id", Map.fetch!(ids, job_id))

  defp remap_cursor(trigger, _ids), do: trigger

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
