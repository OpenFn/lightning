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
  alias Lightning.WebhookAuthMethods
  alias Lightning.Workflows.YamlFormat
  alias Lightning.WorkflowTemplates
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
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
         {:ok, params} <- source_params(body),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             params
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
         {:ok, auth_methods} <- read_auth_methods(conn, workflow, body),
         {:ok, workflow} <-
           workflow
           |> Workflows.change_workflow(body)
           |> Request.validate_matches_path(
             body,
             :project_id,
             workflow.project_id
           )
           |> Request.validate_matches_path(body, :id, workflow.id)
           |> save(conn.assigns.current_resource),
         :ok <-
           attach_auth_methods(
             workflow,
             auth_methods,
             conn.assigns.current_resource
           ) do
      json(conn, %{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  # `webhook_auth_method_ids` on a trigger replaces the methods a request to
  # it must pass. Sending it needs owner or admin, and each id must name a
  # method of the project (a sandbox's are its parent's).
  defp read_auth_methods(conn, workflow, %{"triggers" => triggers})
       when is_list(triggers) do
    wanted =
      for {%{"webhook_auth_method_ids" => ids} = trigger, index} <-
            Enum.with_index(triggers),
          do: {index, trigger["id"], ids}

    with [_ | _] <- wanted,
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             %{project_id: workflow.project_id},
             {:project_users, :write_webhook_auth_method}
           ) do
      resolve_auth_methods(project, wanted)
    else
      [] -> {:ok, []}
      error -> error
    end
  end

  defp read_auth_methods(_conn, _workflow, _body), do: {:ok, []}

  defp resolve_auth_methods(project, wanted) do
    resolved =
      Enum.map(wanted, fn {index, trigger_id, ids} ->
        valid_ids =
          is_list(ids) and Enum.all?(ids, &Lightning.Validators.valid_uuid?/1)

        methods =
          if valid_ids,
            do:
              WebhookAuthMethods.list_by_ids_for_project(project, Enum.uniq(ids)),
            else: []

        ok = valid_ids and length(methods) == length(Enum.uniq(ids))
        {index, trigger_id, methods, ok}
      end)

    case for {index, _id, _methods, false} <- resolved,
             do:
               Errors.entry(
                 ["triggers", index, "webhook_auth_method_ids"],
                 Errors.not_visible()
               ) do
      [] -> {:ok, for({_i, id, methods, true} <- resolved, do: {id, methods})}
      entries -> Errors.refuse(entries)
    end
  end

  defp attach_auth_methods(_workflow, [], _actor), do: :ok

  defp attach_auth_methods(workflow, auth_methods, actor) do
    Enum.each(auth_methods, fn {trigger_id, methods} ->
      case Enum.find(workflow.triggers, &(&1.id == trigger_id)) do
        nil ->
          :ok

        trigger ->
          {:ok, _trigger} =
            WebhookAuthMethods.update_trigger_auth_methods(trigger, methods,
              actor: actor
            )
      end
    end)
  end

  @doc """
  Marks a workflow deleted. Its triggers are disabled and unbound at once; its
  run history stays. A workflow open in the editor answers 409
  `being_edited`.

  ## Examples

      DELETE /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-...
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
           Workflows.mark_for_deletion(workflow, conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end

  @doc """
  Copies a workflow into its own project, with new ids for its jobs, triggers
  and edges. The copy's triggers are disabled and carry no custom path. Takes
  an optional `name`; without one the copy is named `<name> (copy)`, or the
  first free `(copy N)`.

  ## Examples

      POST /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-.../copies
      {"name": "Pipeline v2"}
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    body = conn.body_params

    with {:ok, source} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow},
             Request.param(conn, "workflow_id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         :ok <- Request.check_object(body),
         :ok <-
           body |> Request.unknown_keys([], [:name]) |> Errors.refuse(),
         {:ok, workflow} <-
           %Workflow{}
           |> Workflow.changeset(
             source
             |> Workflows.copy_params(copy_name(body))
             |> remap_client_ids()
             |> Map.put("project_id", source.project_id)
           )
           |> save(conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> json(%{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  defp copy_name(%{"name" => name}) when is_binary(name), do: name
  defp copy_name(_body), do: nil

  @doc """
  Exports a workflow as v2 YAML (`text/yaml`), the format `code` on create
  reads, so an export can be imported again.

  ## Examples

      GET /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-.../yaml
  """
  @spec export_yaml(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def export_yaml(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project,
             Request.param(conn, "workflow_id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         {:ok, yaml} <- YamlFormat.V2.serialize_workflow(workflow) do
      conn
      |> put_resp_content_type("text/yaml")
      |> send_resp(200, yaml)
    end
  end

  # A create starts from the body's own jobs, triggers and edges, from a
  # template (`template_id`) or from v2 YAML (`code`); one source only. The
  # body's `name` wins over the source's.
  @graph_keys ["jobs", "triggers", "edges"]

  defp source_params(body) do
    sources =
      Enum.filter(["template_id", "code"], &Map.has_key?(body, &1)) ++
        if(Enum.any?(@graph_keys, &Map.has_key?(body, &1)),
          do: [:graph],
          else: []
        )

    case sources do
      [_one, _two | _] ->
        Errors.refuse(
          for key <- ["template_id", "code"], Map.has_key?(body, key) do
            Errors.entry([key], {
              "can't be sent with another of template_id, code, or jobs, triggers and edges",
              code: :exclusive
            })
          end
        )

      ["template_id"] ->
        with {:ok, code} <- template_code(body["template_id"]),
             do: from_yaml(code, body, ["template_id"])

      ["code"] ->
        from_yaml(body["code"], body, ["code"])

      _graph_or_nothing ->
        {:ok, body}
    end
  end

  defp template_code(id) do
    case Lightning.Validators.valid_uuid?(id) &&
           WorkflowTemplates.get_template(id) do
      %{code: code} ->
        {:ok, code}

      _missing ->
        Errors.refuse([Errors.entry(["template_id"], Errors.not_visible())])
    end
  end

  defp from_yaml(code, body, location) do
    case YamlFormat.V2Import.parse(code) do
      {:ok, params} ->
        {:ok,
         body
         |> Map.drop(["template_id", "code"])
         |> then(&Map.merge(params, &1))}

      {:error, entries} ->
        Errors.refuse(
          for {["code" | rest], error} <- entries,
              do: Errors.entry(location ++ rest, error)
        )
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
    body = remap_cron_cursor(body, ids)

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

  defp remap_cron_cursor(%{"triggers" => triggers} = body, ids)
       when is_list(triggers) do
    Map.put(
      body,
      "triggers",
      Enum.map(triggers, fn
        %{"cron_cursor_job_id" => cursor} = trigger when is_binary(cursor) ->
          Map.put(trigger, "cron_cursor_job_id", Map.get(ids, cursor, cursor))

        trigger ->
          trigger
      end)
    )
  end

  defp remap_cron_cursor(body, _ids), do: body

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
