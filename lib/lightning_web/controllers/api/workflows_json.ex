defmodule LightningWeb.API.WorkflowsJSON do
  @moduledoc """
  The v2 workflows view: a list is `{"workflows": [...]}` and one workflow
  `{"workflow": {...}}`, each with its jobs, triggers and edges as stored.
  `LightningWeb.API.V3.WorkflowJSON` is v3's.

  `webhook_url/2` builds the URL v3 shows on a webhook trigger.
  """
  alias Lightning.Workflows.Workflow

  def render("index.json", %{page: page}),
    do: %{workflows: Enum.map(page.entries, &workflow/1)}

  @doc """
  A workflow as v2 shows it: its JSON fields but `state`.
  """
  def workflow(workflow),
    do: Map.take(workflow, Workflow.json_fields() -- [:state])

  @doc """
  The URL that starts a webhook trigger's workflow: under its custom path when
  it has one, else under its id. `nil` for any other trigger.
  """
  def webhook_url(%{type: :webhook, custom_path: path}, project_id)
      when is_binary(path) and path != "",
      do: LightningWeb.Endpoint.url() <> "/i/#{project_id}/#{path}"

  def webhook_url(%{type: :webhook, id: id}, _project_id),
    do: LightningWeb.Endpoint.url() <> "/i/#{id}"

  def webhook_url(_trigger, _project_id), do: nil

  @doc """
  A snapshot: the workflow object as it was when the snapshot was taken, with
  its `lock_version` and the snapshot's own `snapshot_id`. A snapshot doesn't
  store `concurrency` or `enable_job_logs`, so they are left out.
  """
  def snapshot(snapshot, workflow) do
    %{
      id: workflow.id,
      snapshot_id: snapshot.id,
      project_id: workflow.project_id,
      name: snapshot.name,
      lock_version: snapshot.lock_version,
      latest: snapshot.lock_version == workflow.lock_version,
      positions: snapshot.positions,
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
            :comment,
            :custom_path,
            :cron_expression,
            :cron_cursor_job_id,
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
            :source_job_id,
            :source_trigger_id,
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
