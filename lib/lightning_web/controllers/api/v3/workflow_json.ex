defmodule LightningWeb.API.V3.WorkflowJSON do
  @moduledoc """
  The v3 workflows view. v2's workflow routes answer with `json/2` in
  `LightningWeb.API.WorkflowsController`, so there is no v2 view to build on.

  A list row carries the workflow's own settings and whether it is `enabled`,
  meaning one of its triggers is. Included triggers, jobs and edges carry only
  what a row could show: never a job's body, a credential, or a trigger's
  webhook settings.
  """
  import LightningWeb.API.Helpers

  @fields ~w(name lock_version concurrency enable_job_logs inserted_at updated_at)a

  def render("index.json", %{
        page: page,
        include: include,
        filters: filters,
        conn: conn
      }) do
    %{
      data:
        Enum.map(page.entries, fn {workflow, enabled?} ->
          %{
            type: "workflows",
            id: workflow.id,
            attributes:
              workflow
              |> Map.take(@fields)
              |> Map.put(:enabled, enabled?),
            relationships: relationships(include, &related(workflow, &1))
          }
        end),
      included:
        included(
          for {workflow, _enabled?} <- page.entries,
              name <- include,
              records <- [related(workflow, name)],
              records != :not_loaded,
              do: records
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  defp related(%{triggers: triggers}, :triggers) when is_list(triggers),
    do: Enum.map(triggers, &trigger/1)

  defp related(%{jobs: jobs}, :jobs) when is_list(jobs),
    do: Enum.map(jobs, &job/1)

  defp related(%{edges: edges}, :edges) when is_list(edges),
    do: Enum.map(edges, &edge/1)

  defp related(_workflow, _name), do: :not_loaded

  defp trigger(trigger),
    do: %{
      type: "triggers",
      id: trigger.id,
      attributes: Map.take(trigger, [:type, :enabled, :cron_expression])
    }

  defp job(job),
    do: %{
      type: "jobs",
      id: job.id,
      attributes: Map.take(job, [:name, :adaptor])
    }

  defp edge(edge),
    do: %{
      type: "edges",
      id: edge.id,
      attributes: Map.take(edge, [:condition_type, :enabled]),
      relationships: %{
        source:
          relationship(
            if edge.source_trigger_id,
              do: %{type: "triggers", id: edge.source_trigger_id},
              else: %{type: "jobs", id: edge.source_job_id}
          ),
        target: relationship(%{type: "jobs", id: edge.target_job_id})
      }
    }
end
