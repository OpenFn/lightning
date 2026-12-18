defmodule LightningWeb.API.WorkflowRequests do
  @moduledoc """
  Reads the bodies of the workflow writes into what `Lightning.Workflows`
  takes, as the request's version reads them, so
  `LightningWeb.API.WorkflowsController` only asks permission, reads, calls the
  context and renders.

  A changeset comes back with `errors_at`, the options
  `LightningWeb.API.Errors.problem/3` needs to point its errors where the body
  sent each field.
  """
  import LightningWeb.API.Version, only: [sigil_V: 2]

  alias Ecto.Changeset
  alias Lightning.Projects.Project
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Version

  @typedoc "Where a changeset's fields sit in the body, for `Errors.problem/3`."
  @type errors_at :: keyword()

  @doc """
  The new workflow `POST /api/projects/:project_id/workflows` sends, as a
  changeset in `project`, read as its version reads it, newest first:

    * `2026-12-01`: a resource document, checked against the OpenAPI spec
      before the domain sees it, every id of the client's choosing and kept. A
      `data.id` in use is 409 `id_taken`, before any refusal of the body.
    * `2022-03-01`: the flat body `v2.20.1` took, whose job and trigger ids
      are the client's own and replaced with new UUIDs.
  """
  @spec new_workflow(Plug.Conn.t(), Project.t()) ::
          {:ok, Changeset.t(Workflow.t()), errors_at()}
          | {:error, Problem.t() | :id_taken}
  def new_workflow(conn, project) do
    cond do
      Version.since?(conn, ~V[2026-12-01]) -> document(conn, project)
      Version.since?(conn, ~V[2022-03-01]) -> flat(conn, project)
    end
  end

  @doc """
  The changes `PATCH` or `PUT /api/projects/:project_id/workflows/:id` sends
  to `workflow`, a flat body at every version. A `project_id` or `id` in it
  must be the path's.
  """
  @spec changes(Plug.Conn.t(), Workflow.t()) ::
          {:ok, Changeset.t(Workflow.t()), errors_at()} | {:error, Problem.t()}
  def changes(conn, workflow) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      changeset =
        workflow
        |> Workflows.change_workflow(body)
        |> Request.validate_matches_path(body, :project_id, workflow.project_id)
        |> Request.validate_matches_path(body, :id, workflow.id)

      {:ok, changeset, []}
    end
  end

  @doc """
  The state `PUT /api/projects/:project_id/workflows/:id/enabled` asks for:
  `:live` for `enabled` true, `:draft` for false. The spec takes a JSON
  boolean or its string, and Ecto's `:boolean` reads both.
  """
  @spec state(Plug.Conn.t(), Workflow.t()) ::
          {:ok, :live | :draft} | {:error, Problem.t()}
  def state(conn, workflow) do
    with {:ok, body} <-
           Request.document(conn, "workflows",
             id: workflow.id,
             spec: "putProjectWorkflowEnabled"
           ),
         :ok <- Errors.refuse(body.entries) do
      enabled =
        {%{}, %{enabled: :boolean}}
        |> Changeset.cast(body.attributes, [:enabled])
        |> Changeset.get_field(:enabled)

      {:ok, if(enabled, do: :live, else: :draft)}
    end
  end

  # The body is checked whole against the spec before the domain sees it, so
  # a domain error never comes from a value the spec refuses. A workflow id
  # in use is 409, before either.
  defp document(conn, project) do
    with {:ok, body} <-
           Request.document(conn, "workflows",
             client_id: true,
             spec: "createProjectWorkflow"
           ),
         :ok <- refuse_taken(body.id),
         :ok <- Errors.refuse(body.entries) do
      {:ok, Workflows.change_new_workflow(project, body.id, body.attributes),
       under: body.attributes_under, sent_at: %{[:id] => [:data, :id]}}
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

  defp flat(conn, project) do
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

      {:ok, changeset, []}
    end
  end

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
