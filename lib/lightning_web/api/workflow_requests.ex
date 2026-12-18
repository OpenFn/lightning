defmodule LightningWeb.API.WorkflowRequests do
  @moduledoc """
  Reads the bodies of the workflow writes into what `Lightning.Workflows`
  takes, as the request's version reads them: a plain map with string keys, in
  the domain's terms, which the context builds its own changesets from.
  `LightningWeb.API.WorkflowsController` only asks permission, reads, calls the
  context and renders.

  A map comes back with `errors_at`, the options
  `LightningWeb.API.Errors.problem/3` needs to point the context's errors
  where the body sent each field.
  """
  import LightningWeb.API.Version, only: [sigil_V: 2]

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.RequestSpec
  alias LightningWeb.API.Version

  @typedoc "Where a changeset's fields sit in the body, for `Errors.problem/3`."
  @type errors_at :: keyword()

  @typedoc """
  How the version writes, for the context's options: `2022-03-01` lets a save
  enable a trigger under the plan's limit (`may_enable: true`); from
  `2026-12-01` only `PUT .../enabled` turns a workflow on.
  """
  @type write_opts :: keyword()

  @may_enable [may_enable: true]

  @doc """
  The attributes of the new workflow `POST /api/projects/:project_id/workflows`
  sends, for `Lightning.Workflows.create_workflow/4`, read as its version
  reads them, newest first:

    * `2026-12-01`: a resource document, checked against the OpenAPI spec
      before the context sees it, every id of the client's choosing and kept,
      `data.id` as `"id"`. A `data.id` in use is 409 `id_taken`, before any
      refusal of the body. It takes no trigger `enabled`: a new workflow's
      triggers start off.
    * `2022-03-01`: the flat body `v2.20.1` took, whose job and trigger ids
      are the client's own and replaced with new UUIDs, and which may enable
      a trigger under the plan's limit. Its own `id` was never read, so it's
      left out.
  """
  @spec new_workflow(Plug.Conn.t()) ::
          {:ok, map(), write_opts(), errors_at()}
          | {:error, Problem.t() | :id_taken}
  def new_workflow(conn) do
    cond do
      Version.since?(conn, ~V[2026-12-01]) -> document(conn)
      Version.since?(conn, ~V[2022-03-01]) -> flat(conn)
    end
  end

  @doc """
  The changes `PATCH` or `PUT /api/projects/:project_id/workflows/:id` sends,
  for `Lightning.Workflows.update_workflow/4`: a flat body at every version,
  passed as sent, a `null` included, since an update may clear a value.

    * `2026-12-01`: checked against the operation's request body in the
      OpenAPI spec first, which takes no trigger `enabled` and no `state`.
    * `2022-03-01`: as `v2.20.1` read it, a trigger's `enabled` included,
      under the plan's limit.
  """
  @spec changes(Plug.Conn.t()) ::
          {:ok, map(), write_opts(), errors_at()} | {:error, Problem.t()}
  def changes(conn) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      cond do
        Version.since?(conn, ~V[2026-12-01]) ->
          with :ok <-
                 Errors.refuse(
                   RequestSpec.validate(update_operation(conn), body, [])
                 ),
               do: {:ok, body, [], []}

        Version.since?(conn, ~V[2022-03-01]) ->
          {:ok, body, @may_enable, []}
      end
    end
  end

  defp update_operation(%Plug.Conn{method: "PATCH"}), do: "patchProjectWorkflow"
  defp update_operation(%Plug.Conn{method: "PUT"}), do: "putProjectWorkflow"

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

  # The body is checked whole against the spec before the context sees it, so
  # a domain error never comes from a value the spec refuses. A workflow id
  # in use is 409, before either.
  defp document(conn) do
    with {:ok, body} <-
           Request.document(conn, "workflows",
             client_id: true,
             spec: "createProjectWorkflow"
           ),
         :ok <- refuse_taken(body.id),
         :ok <- Errors.refuse(body.entries) do
      attrs =
        if body.id,
          do: Map.put(body.attributes, "id", body.id),
          else: body.attributes

      {:ok, attrs, [],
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

  defp flat(conn) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      {:ok, body |> Map.delete("id") |> remap_client_ids(), @may_enable, []}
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
