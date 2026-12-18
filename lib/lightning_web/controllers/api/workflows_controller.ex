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
  trigger, and an update removes no trigger. On create at `2022-03-01`, the ids
  of jobs and triggers are the client's own and are replaced with new UUIDs;
  from `2026-12-01` they are stored as sent. A workflow open in the editor
  can't be updated, but it can be turned on or off and deleted, as the
  workflow list allows.

  Turning a workflow on and off (`PUT .../enabled`) and deleting it are new
  in `2026-12-01` and answer an earlier version 404.

  Errors are problem documents (`LightningWeb.API.FallbackController`), checked
  in this order: the token's scope, the caller's standing and role, the
  workflow being open in the editor, the body, then the plan limit.

  ## Examples

      GET /api/workflows
      GET /api/workflows?project_id=a1b2c3d4-...
      GET /api/workflows/a1b2c3d4-...
      POST /api/projects/a1b2c3d4-.../workflows
      PATCH /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-...
      PUT /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../enabled
      DELETE /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-...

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

  import LightningWeb.API.Version,
    only: [sigil_V: 2, put_view_since: 2, require_since: 2]

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.API.WorkflowsJSON

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view. Only the project's list renders through a view; the other
  # actions answer with `json/2` and `WorkflowsJSON.workflow/1` at every
  # version.
  plug :put_view_since, %{~V[2026-12-01] => LightningWeb.API.WorkflowsJSONAPI}

  plug :require_since, ~V[2026-12-01] when action in [:put_enabled, :delete]

  @access_project {:project_users, :access_project}

  # What a single-workflow answer in the JSON:API view carries, so a caller
  # sees the whole workflow it changed.
  @whole [:triggers, :jobs, :edges]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @doc """
  Lists workflows.

  With `project_id`, in the path or the query, lists that project's workflows,
  deleted ones left out, by name; a project the caller can't see answers 403
  `forbidden`. `LightningWeb.API.Filters.workflows/1` reads the request as its
  version does: `2022-03-01` lists every workflow with its jobs, triggers and
  edges; `2026-12-01` lists a page (`page`, `page_size`) and includes only what `include` names
  (see `Filters.workflows/1`).

  Without `project_id`, in `2022-03-01`'s shape at every version, lists the workflows of every project the
  caller can access.

  ## Examples

      GET /api/workflows
      GET /api/workflows?project_id=a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d/workflows
      GET /api/projects/a1b2c3d4-.../workflows?include=triggers,jobs
      (with `Lightning-API-Version: 2026-12-01`)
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
      page =
        Workflows.paginate_project_workflows(project.id, page, include: include)

      render(conn, "index.json",
        page: page,
        activity: Workflows.workflow_activity(page.entries, include),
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
  Creates a workflow in the path's project, with its jobs, triggers and edges,
  all in one transaction.

  The body is read as the request's version reads it (`read_new_workflow/2`).
  `2022-03-01` takes the workflow's fields flat, and replaces the ids of jobs
  and triggers, which edges name them by, with new UUIDs. From `2026-12-01` it
  is a resource document whose attributes carry the fields and the `triggers`,
  `jobs` and `edges` lists; every id in it, `data.id` included, is the
  client's own UUID and is stored as sent. A workflow id already in use is 409
  `id_taken`; a job, trigger or edge id already in use is a `taken` entry.

  A refused body answers one 422 with every error in it, and the plan limit on
  enabled triggers is checked only once the body is valid (402
  `exceeds_limit`). The workflow is created a draft, its triggers enabled as
  sent, as the workflow editor saves a new one.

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
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow}
           ),
         {:ok, new} <- read_new_workflow(conn, project),
         {:ok, workflow} <-
           save(new.changeset, conn.assigns.current_resource,
             entries: new.entries,
             under: new.under
           ) do
      conn
      |> put_status(:created)
      |> put_resp_header(
        "location",
        ~p"/api/projects/#{project}/workflows/#{workflow}"
      )
      |> render("show.json", workflow: workflow, include: @whole)
    end
  end

  # The one place create's versions differ: how the body is read. Each version
  # is a branch, newest first.
  defp read_new_workflow(conn, project) do
    cond do
      Version.since?(conn, ~V[2026-12-01]) -> read_document(conn, project)
      Version.since?(conn, ~V[2022-03-01]) -> read_flat(conn, project)
    end
  end

  defp read_flat(conn, project) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      changeset =
        %Workflow{}
        |> Workflow.changeset(
          body
          |> remap_client_ids()
          |> Map.put("project_id", project.id)
        )
        |> Request.validate_matches_path(body, :project_id, project.id)

      {:ok, %{changeset: changeset, entries: [], under: []}}
    end
  end

  @attributes [
    :name,
    :concurrency,
    :enable_job_logs,
    :positions,
    :triggers,
    :jobs,
    :edges
  ]

  # The keys each item of a list takes, as the workflow list gives them, with
  # an id naming another record as its `_id` key.
  @item_keys %{
    "triggers" => [
      :id,
      :type,
      :enabled,
      :cron_expression,
      :cron_cursor_job_id,
      :comment,
      :custom_path,
      :webhook_reply,
      :webhook_response_config
    ],
    "jobs" => [
      :id,
      :name,
      :adaptor,
      :body,
      :project_credential_id,
      :keychain_credential_id
    ],
    "edges" => [
      :id,
      :source_trigger_id,
      :source_job_id,
      :target_job_id,
      :condition_type,
      :condition_expression,
      :condition_label,
      :enabled
    ]
  }

  defp read_document(conn, project) do
    with {:ok, body} <-
           Request.document(conn, "workflows",
             client_id: true,
             attributes: @attributes
           ),
         :ok <- refuse_taken(body.id),
         # A list that isn't a list of objects can't reach the changeset,
         # which has no code for it, so it answers alone.
         :ok <- Errors.refuse(shape_entries(body)) do
      changeset =
        %Workflow{id: body.id}
        |> Workflow.changeset(Map.put(body.attributes, "project_id", project.id))
        |> Changeset.unique_constraint(:id, name: "workflows_pkey")

      {:ok,
       %{
         changeset: changeset,
         entries: body.entries ++ item_entries(body) ++ target_entries(body),
         under: body.attributes_under
       }}
    end
  end

  # A workflow id in use anywhere, a deleted workflow's too, is never an
  # update.
  defp refuse_taken(nil), do: :ok

  defp refuse_taken(id) do
    case Workflows.get_project_id(id) do
      {:ok, _project_id} -> {:error, :id_taken}
      {:error, :not_found} -> :ok
    end
  end

  defp shape_entries(%Request.Body{} = body) do
    %{attributes: attributes, attributes_under: under, entries: entries} = body

    shape =
      for key <- Map.keys(@item_keys),
          Map.has_key?(attributes, key),
          entry <- list_of_objects(attributes[key], under ++ [key]),
          do: entry

    if shape == [], do: [], else: entries ++ shape
  end

  defp list_of_objects(items, path) when is_list(items) do
    for {item, index} <- Enum.with_index(items),
        not is_map(item),
        do: Errors.entry(path ++ [index], {"is invalid", code: :type})
  end

  defp list_of_objects(_items, path),
    do: [Errors.entry(path, {"is invalid", code: :type})]

  # Every edge leads to a job. The edge changeset lets the target go, for an
  # edge whose job is deleted under it, but nothing creates one like that.
  defp target_entries(%Request.Body{
         attributes: attributes,
         attributes_under: under
       }) do
    for {edge, index} <- Enum.with_index(attributes["edges"] || []),
        is_nil(edge["target_job_id"]),
        do:
          Errors.entry(
            under ++ ["edges", index, "target_job_id"],
            {"can't be blank", code: :required}
          )
  end

  defp item_entries(%Request.Body{
         attributes: attributes,
         attributes_under: under
       }) do
    for {key, accepted} <- @item_keys,
        items = attributes[key],
        is_list(items),
        {item, index} <- Enum.with_index(items),
        is_map(item),
        entry <- Request.unknown_keys(item, under ++ [key, index], accepted),
        do: entry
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
  Turns a workflow on or off, as the workflow list's toggle does, from a
  resource document whose one attribute is `enabled`:

      {"data": {"type": "workflows", "attributes": {"enabled": true}}}

  `data.id` may be sent and must be the path's. `true` makes the state `live`
  and enables every trigger, together, asking the plan limit first when a
  trigger would be enabled (402 `exceeds_limit`); `false` makes it `draft` and
  disables them. Sending the value the workflow already has changes nothing
  and records nothing. A missing `enabled`, or one that isn't a boolean, is
  422 at `#/data/attributes/enabled`.

  New in `2026-12-01`; answers the workflow, with its triggers, jobs and
  edges.

  ## Examples

      PUT /api/projects/a1b2c3d4-.../workflows/e5f6a7b8-.../enabled
  """
  @spec put_enabled(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def put_enabled(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :toggle_workflow_state},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2, include: @whole)
           ),
         {:ok, body} <-
           Request.document(conn, "workflows",
             id: workflow.id,
             attributes: [:enabled]
           ),
         {:ok, enabled} <- read_enabled(body),
         {:ok, workflow} <-
           Workflows.transition_state(
             workflow,
             if(enabled, do: :live, else: :draft),
             conn.assigns.current_resource
           ) do
      render(conn, "show.json", workflow: workflow, include: @whole)
    end
  end

  # Strictly a JSON boolean: Ecto's `:boolean` cast would also take "true"
  # and "0".
  defp read_enabled(%Request.Body{attributes: attributes} = body) do
    path = body.attributes_under ++ [:enabled]

    {enabled, entries} =
      case Map.get(attributes, "enabled") do
        value when is_boolean(value) ->
          {value, []}

        nil ->
          {nil, [Errors.entry(path, {"can't be blank", code: :required})]}

        _other ->
          {nil, [Errors.entry(path, {"is invalid", code: :type})]}
      end

    with :ok <- Errors.refuse(body.entries ++ entries), do: {:ok, enabled}
  end

  @doc """
  Deletes a workflow as the workflow list does: it is marked deleted, its
  name freed and its triggers disabled, and it is 404 on every route after.

  New in `2026-12-01`; answers 204 with no body.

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
         {:ok, _changes} <-
           Workflows.mark_for_deletion(workflow, conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end

  defp refuse_being_edited(workflow) do
    if Presence.has_any_presence?(workflow),
      do: {:error, :being_edited},
      else: :ok
  end

  # The body is checked whole before the plan limit, so a 422 never
  # carries a limit and a 402 never carries a field error. `entries` are the
  # body's own errors, answered with the changeset's; `under` is where the
  # changeset's fields sit in the body.
  defp save(changeset, user, opts \\ []) do
    entries = Keyword.get(opts, :entries, [])
    under = Keyword.get(opts, :under, [])
    changeset = GraphRules.validate(changeset)

    with :ok <- refuse_invalid(changeset, entries, under),
         :ok <- WorkflowUsageLimiter.limit_workflow_activation(changeset) do
      case Workflows.save_workflow(changeset, user) do
        {:error, %Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: {:error, :id_taken},
            else: {:error, Errors.problem(changeset, %{}, under: under)}

        saved_or_refused ->
          saved_or_refused
      end
    end
  end

  defp refuse_invalid(%Changeset{valid?: true}, [], _under), do: :ok

  defp refuse_invalid(changeset, [], under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}

  defp refuse_invalid(changeset, entries, under),
    do:
      Errors.refuse(
        entries ++ Errors.from_changeset(changeset, %{}, under: under)
      )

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
