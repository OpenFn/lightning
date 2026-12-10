defmodule LightningWeb.API.WorkflowHistoryController do
  @moduledoc """
  A workflow's past versions: its snapshots, one per save that changed it
  and numbered by `lock_version`, and the hashes saves recorded with where
  they came from. Snapshots are read-only: no route changes one.

  Any member of the workflow's project may read them. On these top-level
  routes, only the service account hears 404 or 400 for an id; anyone else
  hears 403 `forbidden` (`LightningWeb.API.Target.in_project_of/5`).
  """
  use LightningWeb, :controller

  alias Lightning.Workflows
  alias Lightning.Workflows.Snapshot
  alias Lightning.WorkflowVersions
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback LightningWeb.API.FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  def snapshots(conn, params) do
    with {:ok, workflow} <- workflow(conn) do
      page = Snapshot.paginate_for(workflow, Filters.page(params))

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

  def snapshot(conn, _params) do
    with {:ok, workflow} <- workflow(conn),
         {:ok, id} <- Request.id(Request.param(conn, "snapshot_id")),
         {:ok, snapshot} <- Snapshot.fetch_for(workflow, id) do
      json(conn, %{
        snapshot: %{
          id: workflow.id,
          snapshot_id: snapshot.id,
          lock_version: snapshot.lock_version,
          latest: snapshot.lock_version == workflow.lock_version,
          name: snapshot.name,
          project_id: workflow.project_id,
          positions: snapshot.positions,
          inserted_at: snapshot.inserted_at,
          jobs: Enum.map(snapshot.jobs, &plain/1),
          triggers: Enum.map(snapshot.triggers, &plain/1),
          edges: Enum.map(snapshot.edges, &plain/1)
        }
      })
    end
  end

  def versions(conn, params) do
    with {:ok, workflow} <- workflow(conn) do
      page = WorkflowVersions.paginate_for(workflow, Filters.page(params))

      json(conn, %{
        data:
          Enum.map(page.entries, fn version ->
            %{
              hash: version.hash,
              source: version.source,
              inserted_at: version.inserted_at
            }
          end),
        links: Helpers.pagination_links(conn, page, %{})
      })
    end
  end

  # An embedded snapshot record as a plain map: its fields, with nested embeds
  # made plain too and unloaded associations left out.
  defp plain(%_{} = struct) do
    struct
    |> Map.from_struct()
    |> Map.delete(:__meta__)
    |> Enum.reject(fn {_key, value} ->
      match?(%Ecto.Association.NotLoaded{}, value)
    end)
    |> Map.new(fn
      {key, %DateTime{} = value} -> {key, value}
      {key, %_{} = value} -> {key, plain(value)}
      pair -> pair
    end)
  end

  defp workflow(conn),
    do:
      Target.in_project_of(
        conn.assigns.scope,
        Request.param(conn, "workflow_id"),
        {:project_users, :access_project},
        &Workflows.get_project_id/1,
        &Workflows.get_workflow_for_project/2
      )
end
