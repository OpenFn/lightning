defmodule LightningWeb.API.WorkflowsJSONAPI do
  @moduledoc """
  The workflows list as a JSON:API document, which
  `LightningWeb.API.WorkflowsController` answers from `2026-12-01`.
  `LightningWeb.API.WorkflowsJSON` is the list before it, and every
  single-workflow route at every version.

  A workflow, and each included trigger, job and edge, carries every field the
  `WorkflowsJSON` list does, so a client can build a whole workflow from it. Ids that name
  another record are relationships: a workflow's `project`, a job's
  `project_credential` and `keychain_credential`, a trigger's
  `cron_cursor_job`, an edge's `source` and `target`. Those always carry their
  identifier, or `null`, since the row holds it; the records go in `included`
  only when `include` names them.

  Whether a workflow is live is the client's to work out from its triggers'
  `enabled`, with `include=triggers`.

  `include=stats` brings a `workflow-stats` record per workflow, with the
  workflow's id: the work orders active in the workflow dashboard's window, how
  many of them failed, and `since`, the window's start.
  `include=last_work_order` brings the workflow's `work-orders` record with the
  latest activity ever, `null` when there is none. These go on the workflow
  list only: the projects routes include no workflow relationships.

  `include=jobs.project_credential` brings each job's `project-credentials`
  join row and the `credentials` it points at, as `include=members` on a
  project brings memberships and their users. `include=jobs.keychain_credential`
  brings `keychain-credentials` and their default `credentials` the same way.
  A credential carries what the job panel in the workflow editor shows (name,
  schema, OAuth client name), never its body, tokens or owner. A trigger never
  carries its webhook auth methods.
  """
  import LightningWeb.API.JSONAPI

  # Included through the workflow's jobs; the workflow has no relationship of
  # these names.
  @nested [:"jobs.project_credential", :"jobs.keychain_credential"]

  @fields ~w(name lock_version concurrency enable_job_logs positions state inserted_at updated_at)a

  def render("index.json", %{
        page: page,
        activity: activity,
        include: include,
        filters: filters,
        conn: conn
      }) do
    %{
      data: Enum.map(page.entries, &workflow(&1, include, activity)),
      included:
        included(
          for workflow <- page.entries,
              name <- include,
              records <- [related(workflow, name, activity)],
              records != :not_loaded,
              do: records
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  # One workflow a write answers with, and the records `include` names.
  def render("show.json", %{workflow: workflow, include: include}),
    do: %{
      data: workflow(workflow, include),
      included:
        included(
          for name <- include,
              records = related(workflow, name),
              records != :not_loaded,
              do: records
        )
    }

  @doc """
  A `workflows` resource object, the one shape every response gives a
  workflow, the projects routes' `include=workflows` too. It always carries its
  `project`, and a relationship for each of `include`'s `:triggers`, `:jobs`
  and `:edges` that is loaded, and each of `:stats` and `:last_work_order` in
  `activity` (`Lightning.Workflows.workflow_activity/2`), which only the
  workflow list passes.
  """
  def workflow(workflow, include, activity \\ %{}) do
    %{
      type: "workflows",
      id: workflow.id,
      attributes: Map.take(workflow, @fields),
      relationships:
        include
        |> Kernel.--(@nested)
        |> relationships(&related(workflow, &1, activity))
        |> Map.put(:project, to_one("projects", workflow.project_id))
    }
  end

  defp related(%{triggers: triggers}, :triggers) when is_list(triggers),
    do: Enum.map(triggers, &trigger/1)

  defp related(%{jobs: jobs}, :jobs) when is_list(jobs),
    do: Enum.map(jobs, &job/1)

  defp related(%{edges: edges}, :edges) when is_list(edges),
    do: Enum.map(edges, &edge/1)

  defp related(workflow, :"jobs.project_credential"),
    do: jobs_related(workflow, & &1.project_credential, &project_credential/1)

  defp related(workflow, :"jobs.keychain_credential"),
    do: jobs_related(workflow, & &1.keychain_credential, &keychain_credential/1)

  defp related(_workflow, _name), do: :not_loaded

  # Activity sits beside the workflows, by workflow id; a name it lacks wasn't
  # loaded.
  defp related(workflow, name, activity) when is_map_key(activity, name),
    do: activity_related(name, workflow.id, activity[name][workflow.id])

  defp related(workflow, name, _activity), do: related(workflow, name)

  defp activity_related(:stats, workflow_id, stats),
    do: workflow_stats(workflow_id, stats)

  defp activity_related(:last_work_order, _workflow_id, nil), do: nil

  defp activity_related(:last_work_order, _workflow_id, work_order),
    do: work_order(work_order)

  defp jobs_related(%{jobs: jobs}, _get, _render) when not is_list(jobs),
    do: :not_loaded

  defp jobs_related(%{jobs: jobs}, get, render),
    do: for(job <- jobs, record = get.(job), record, do: render.(record))

  defp trigger(trigger),
    do: %{
      type: "triggers",
      id: trigger.id,
      attributes:
        Map.take(trigger, [
          :type,
          :enabled,
          :cron_expression,
          :comment,
          :custom_path,
          :webhook_reply,
          :webhook_response_config
        ]),
      relationships: %{
        cron_cursor_job: to_one("jobs", trigger.cron_cursor_job_id)
      }
    }

  defp job(job),
    do: %{
      type: "jobs",
      id: job.id,
      attributes: Map.take(job, [:name, :adaptor, :body]),
      relationships: %{
        project_credential:
          to_one("project-credentials", job.project_credential_id),
        keychain_credential:
          to_one("keychain-credentials", job.keychain_credential_id)
      }
    }

  defp edge(edge),
    do: %{
      type: "edges",
      id: edge.id,
      attributes:
        Map.take(edge, [
          :condition_type,
          :condition_expression,
          :condition_label,
          :enabled
        ]),
      relationships: %{
        source:
          if(edge.source_trigger_id,
            do: to_one("triggers", edge.source_trigger_id),
            else: to_one("jobs", edge.source_job_id)
          ),
        target: to_one("jobs", edge.target_job_id)
      }
    }

  # Its id is the workflow's: one per workflow, counted when it was asked for.
  defp workflow_stats(workflow_id, stats),
    do: %{
      type: "workflow-stats",
      id: workflow_id,
      attributes:
        Map.take(stats, [:work_orders_count, :failed_work_orders_count, :since])
    }

  # No snapshot: how a work order names the version of its workflow it ran on
  # is still open.
  defp work_order(work_order),
    do: %{
      type: "work-orders",
      id: work_order.id,
      attributes:
        Map.take(work_order, [:state, :inserted_at, :updated_at, :last_activity]),
      relationships: %{
        workflow: to_one("workflows", work_order.workflow_id),
        trigger: to_one("triggers", work_order.trigger_id),
        dataclip: to_one("dataclips", work_order.dataclip_id)
      }
    }

  # A join row and the credential it points at, as `include=members` on a
  # project brings memberships and their users.
  defp project_credential(project_credential),
    do: [
      %{
        type: "project-credentials",
        id: project_credential.id,
        attributes: Map.take(project_credential, [:inserted_at, :updated_at]),
        relationships: %{
          project: to_one("projects", project_credential.project_id),
          credential: to_one("credentials", project_credential.credential_id)
        }
      },
      credential(project_credential.credential)
    ]

  defp keychain_credential(keychain_credential),
    do: [
      %{
        type: "keychain-credentials",
        id: keychain_credential.id,
        attributes:
          Map.take(keychain_credential, [
            :name,
            :path,
            :inserted_at,
            :updated_at
          ]),
        relationships: %{
          project: to_one("projects", keychain_credential.project_id),
          default_credential:
            to_one("credentials", keychain_credential.default_credential_id)
        }
      },
      credential(keychain_credential.default_credential)
    ]

  # What the workflow editor's job panel shows of a credential; never its
  # bodies, tokens or owner.
  defp credential(nil), do: nil

  defp credential(credential),
    do: %{
      type: "credentials",
      id: credential.id,
      attributes: %{
        name: credential.name,
        schema: credential.schema,
        external_id: credential.external_id,
        oauth_client_name:
          credential.oauth_client && credential.oauth_client.name,
        inserted_at: credential.inserted_at,
        updated_at: credential.updated_at
      }
    }

  defp to_one(_type, nil), do: relationship(nil)
  defp to_one(type, id), do: relationship(%{type: type, id: id})
end
