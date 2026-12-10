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
  alias Lightning.WebhookAuthMethods
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias Lightning.Workflows.YamlFormat.V2, as: YamlV2
  alias Lightning.Workflows.YamlFormat.V2Import, as: YamlV2Import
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
         {:ok, attrs} <- expand_source(body),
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
         :ok <- refuse_read_only(workflow),
         :ok <- Request.check_object(body),
         {:ok, auth_sets} <- read_auth_sets(conn, body),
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
         :ok <- apply_auth_sets(workflow, auth_sets, conn) do
      json(conn, %{workflow: WorkflowsJSON.workflow(workflow)})
    end
  end

  @doc """
  Exports a workflow as v2 YAML, the format `yaml` on create reads, as
  `{"yaml": "..."}`. Any member who can read the workflow may export it.

  ## Examples

      GET /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-.../yaml
  """
  @spec export(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def export(conn, _params) do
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
         {:ok, yaml} <- YamlV2.serialize_workflow(workflow) do
      json(conn, %{yaml: yaml})
    end
  end

  @doc """
  Copies a workflow into the same project, with new ids for it and its jobs,
  triggers and edges. The copy's triggers are disabled and carry no custom
  path, so it never fires until someone turns it on. `name` is optional;
  without it the copy is named after the original, made unique in the
  project.

  ## Examples

      POST /api/projects/a1b2c3d4-.../workflows/a1b2c3d4-.../copies
      {"name": "Pipeline (copy)"}
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    body = conn.body_params

    with {:ok, workflow} <-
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
           body
           |> Request.unknown_keys([], [:name])
           |> Errors.refuse(),
         {:ok, copy} <-
           %Workflow{}
           |> Workflow.changeset(
             workflow
             |> copy_attrs(body["name"])
             |> remap_client_ids()
             |> Map.put("project_id", workflow.project_id)
           )
           |> save(conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> json(%{workflow: WorkflowsJSON.workflow(copy)})
    end
  end

  defp copy_attrs(workflow, name) do
    attrs =
      workflow
      |> WorkflowsJSON.workflow()
      |> Jason.encode!()
      |> Jason.decode!()

    %{
      "name" =>
        if(is_binary(name),
          do: name,
          else:
            Workflows.unique_workflow_name(workflow.name, workflow.project_id)
        ),
      "concurrency" => attrs["concurrency"],
      "enable_job_logs" => attrs["enable_job_logs"],
      "jobs" => Enum.map(attrs["jobs"], &Map.drop(&1, ["workflow_id"])),
      "triggers" =>
        Enum.map(
          attrs["triggers"],
          &(&1
            |> Map.drop(["workflow_id", "custom_path"])
            |> Map.put("enabled", false))
        ),
      "edges" => Enum.map(attrs["edges"], &Map.drop(&1, ["id", "workflow_id"]))
    }
  end

  @doc """
  Deletes a workflow: marks it deleted and disables its triggers straight
  away, so they stop firing. Its run history stays. A workflow open in the
  editor answers 409 `being_edited`.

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
           delete_result(
             Workflows.mark_for_deletion(workflow, conn.assigns.current_resource)
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp delete_result({:ok, changes}), do: {:ok, changes}
  defp delete_result({:error, _step, %Changeset{} = cs, _}), do: {:error, cs}
  defp delete_result({:error, :audit, _value, _}), do: {:error, :audit_failed}

  # A trigger in an update may carry `webhook_auth_method_ids`, the set of
  # the project's auth methods a webhook request must pass, which replaces the
  # trigger's set. Choosing them is an owner's or admin's
  # (`:write_webhook_auth_method`), and a sandbox uses its parent's methods, so
  # it can't choose them. Each id must name a method of the project.
  defp read_auth_sets(conn, %{"triggers" => triggers}) when is_list(triggers) do
    sets =
      for {%{"webhook_auth_method_ids" => ids} = trigger, index} <-
            Enum.with_index(triggers),
          do: {index, trigger["id"], ids}

    if sets == [], do: {:ok, []}, else: check_auth_sets(conn, sets)
  end

  defp read_auth_sets(_conn, _body), do: {:ok, []}

  defp check_auth_sets(conn, sets) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :write_webhook_auth_method}
           ),
         :ok <- if(project.parent_id, do: {:error, :forbidden}, else: :ok),
         %Lightning.Accounts.User{} <- conn.assigns.current_resource do
      {sets, entries} =
        Enum.map_reduce(sets, [], fn {index, trigger_id, ids}, entries ->
          pointer = ["triggers", index, "webhook_auth_method_ids"]

          if is_list(ids) and
               Enum.all?(ids, &match?({:ok, _}, Ecto.UUID.cast(&1))) do
            ids = Enum.uniq(ids)
            methods = WebhookAuthMethods.list_by_ids(project.id, ids)

            if length(methods) == length(ids),
              do: {{trigger_id, methods}, entries},
              else:
                {nil, [Errors.entry(pointer, Errors.not_visible()) | entries]}
          else
            {nil, [Errors.entry(pointer, {"is invalid", code: :type}) | entries]}
          end
        end)

      with :ok <- Errors.refuse(Enum.reverse(entries)), do: {:ok, sets}
    else
      {:error, _reason} = refused -> refused
      _not_a_person -> {:error, :forbidden}
    end
  end

  defp apply_auth_sets(_workflow, [], _conn), do: :ok

  defp apply_auth_sets(workflow, sets, conn) do
    Enum.each(sets, fn {trigger_id, methods} ->
      trigger = Enum.find(workflow.triggers, &(&1.id == trigger_id))

      if trigger do
        {:ok, _} =
          WebhookAuthMethods.update_trigger_auth_methods(trigger, methods,
            actor: conn.assigns.current_resource
          )
      end
    end)
  end

  # A live workflow is read-only on its own project (main) for every role; it
  # is edited in a sandbox, or after it is switched to draft
  # (`Lightning.Workflows.editable_state?/2`).
  defp refuse_read_only(workflow) do
    project = Lightning.Projects.get_project!(workflow.project_id)

    if Workflows.editable_state?(workflow, project),
      do: :ok,
      else: {:error, :forbidden}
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

  # A create may start from YAML (`yaml`) or a published template
  # (`template_id`) in place of `jobs`, `triggers` and `edges`. Either is read
  # into the same attributes a client would send, with the YAML's step ids as
  # client ids; a `name` in the body wins over the document's.
  @graph_keys ["jobs", "triggers", "edges"]

  defp expand_source(body) when is_map(body) do
    sources = Enum.filter(["yaml", "template_id"], &Map.has_key?(body, &1))

    case sources do
      [] ->
        {:ok, body}

      [source] ->
        with :ok <- refuse_mixed(body, source),
             {:ok, yaml} <- source_yaml(source, body[source]),
             {:ok, attrs} <- parse_yaml(source, yaml) do
          {:ok,
           body
           |> Map.drop([source])
           |> Map.merge(attrs, fn
             "name", given, _from_yaml when is_binary(given) -> given
             _key, _given, from_yaml -> from_yaml
           end)}
        end

      [_, _] ->
        Errors.refuse([
          Errors.entry(["template_id"], {
            "can't be sent with yaml",
            code: :exclusive
          })
        ])
    end
  end

  defp refuse_mixed(body, source) do
    body
    |> Map.take(@graph_keys)
    |> Map.keys()
    |> Enum.map(
      &Errors.entry([&1], {"can't be sent with #{source}", code: :exclusive})
    )
    |> Errors.refuse()
  end

  defp source_yaml("yaml", yaml) when is_binary(yaml), do: {:ok, yaml}

  defp source_yaml("yaml", _not_a_string),
    do: Errors.refuse([Errors.entry(["yaml"], {"is invalid", code: :type})])

  defp source_yaml("template_id", id) do
    case id |> cast_uuid() |> get_template_safe() do
      %{code: code} ->
        {:ok, code}

      nil ->
        Errors.refuse([Errors.entry(["template_id"], Errors.not_visible())])
    end
  end

  defp cast_uuid(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp get_template_safe(nil), do: nil
  defp get_template_safe(id), do: Lightning.WorkflowTemplates.get_template(id)

  defp parse_yaml(source, yaml) do
    case YamlV2Import.parse(yaml) do
      {:ok, attrs} ->
        {:ok, attrs}

      {:error, {:yaml, reason}} ->
        Errors.refuse([Errors.entry([source], {reason, code: :format})])

      {:error, {:shape, reason}} ->
        Errors.refuse([Errors.entry([source], {reason, code: :invalid})])
    end
  end

  # On create, jobs and triggers carry ids of the client's choosing, which the
  # edges refer to. Each becomes a new UUID; an edge naming an id no job or
  # trigger carries keeps it, so the changeset reports it where it was sent.
  defp remap_client_ids(body) do
    {body, ids} = remap_ids(body, "jobs", %{})
    {body, ids} = remap_ids(body, "triggers", ids)

    body =
      case body do
        %{"edges" => edges} when is_list(edges) ->
          Map.put(body, "edges", Enum.map(edges, &remap_edge(&1, ids)))

        _no_edges ->
          body
      end

    case body do
      %{"triggers" => triggers} when is_list(triggers) ->
        Map.put(body, "triggers", Enum.map(triggers, &remap_edge(&1, ids)))

      _no_triggers ->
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
      when key in [
             "source_job_id",
             "source_trigger_id",
             "target_job_id",
             "cron_cursor_job_id"
           ] ->
        {key, Map.get(ids, value, value)}

      pair ->
        pair
    end)
  end

  defp remap_edge(edge, _ids), do: edge
end
