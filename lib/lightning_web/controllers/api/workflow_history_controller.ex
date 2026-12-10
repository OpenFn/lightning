defmodule LightningWeb.API.WorkflowHistoryController do
  @moduledoc """
  A workflow's past versions, read only: its snapshots, one per save that
  changed it and numbered by `lock_version`, and the hashes of its versions with
  where each save came from.

  Any member who can open the workflow's project may read them, through
  `{:project_users, :access_project}`. The workflow's parent is the instance,
  so an unknown or malformed id is 403 `forbidden` except to the service
  account (`LightningWeb.API.Target.in_project_of/5`). There are no write
  routes: a past version can't be changed.

  ## Examples

      GET /api/workflows/a1b2c3d4-.../snapshots
      GET /api/workflows/a1b2c3d4-.../snapshots/e5f6a7b8-...
      GET /api/workflows/a1b2c3d4-.../versions
  """
  use LightningWeb, :controller

  alias Lightning.Workflows
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  @access_project {:project_users, :access_project}

  plug LightningWeb.Plugs.AuthorizeAction, @access_project

  @doc "A page of the workflow's snapshots, newest first."
  @spec snapshots(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def snapshots(conn, params) do
    with {:ok, workflow} <- workflow(conn) do
      page = Workflows.paginate_snapshots(workflow, Filters.page(params))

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
        meta: Helpers.page_meta(page),
        links: Helpers.pagination_links(conn, page, [])
      })
    end
  end

  @doc "One snapshot: the workflow as it was, with its `lock_version`."
  @spec snapshot(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def snapshot(conn, _params) do
    with {:ok, workflow} <- workflow(conn),
         {:ok, snapshot_id} <-
           Request.id(Request.param(conn, "snapshot_id")),
         {:ok, snapshot} <-
           Workflows.get_snapshot_for_workflow(workflow.id, snapshot_id) do
      json(conn, %{snapshot: snapshot_json(snapshot, workflow)})
    end
  end

  @doc "A page of the workflow's version hashes and their sources, newest first."
  @spec versions(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def versions(conn, params) do
    with {:ok, workflow} <- workflow(conn) do
      page = Workflows.paginate_versions(workflow, Filters.page(params))

      json(conn, %{
        data:
          Enum.map(
            page.entries,
            &Map.take(&1, [:hash, :source, :inserted_at])
          ),
        meta: Helpers.page_meta(page),
        links: Helpers.pagination_links(conn, page, [])
      })
    end
  end

  defp workflow(conn) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      @access_project,
      &Workflows.get_project_id/1,
      &Workflows.get_workflow_for_project/2
    )
  end

  defp snapshot_json(snapshot, workflow) do
    %{
      id: workflow.id,
      snapshot_id: snapshot.id,
      name: snapshot.name,
      project_id: workflow.project_id,
      lock_version: snapshot.lock_version,
      latest: snapshot.lock_version == workflow.lock_version,
      inserted_at: snapshot.inserted_at,
      jobs:
        Enum.map(
          snapshot.jobs,
          &Map.take(&1, [
            :id,
            :name,
            :body,
            :adaptor,
            :project_credential_id,
            :keychain_credential_id
          ])
        ),
      triggers:
        Enum.map(snapshot.triggers, fn trigger ->
          trigger
          |> Map.take([
            :id,
            :type,
            :enabled,
            :cron_expression,
            :cron_cursor_job_id,
            :custom_path,
            :comment,
            :webhook_reply
          ])
          |> Map.put(
            :webhook_response_config,
            trigger.webhook_response_config &&
              Map.take(trigger.webhook_response_config, [
                :success_code,
                :error_code
              ])
          )
        end),
      edges:
        Enum.map(
          snapshot.edges,
          &Map.take(&1, [
            :id,
            :source_trigger_id,
            :source_job_id,
            :target_job_id,
            :condition_type,
            :condition_expression,
            :condition_label,
            :enabled
          ])
        )
    }
  end
end
