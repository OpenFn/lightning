defmodule LightningWeb.API.ProjectJSON do
  @moduledoc """
  The projects view, for every version.

  A single project's document links to the project, not to the request, since
  a `POST` names the collection. `GET /api/projects/:id` takes the list's
  includes and builds the project and its `included` records the same way.

  `include=workflows` puts each project's workflows in `included`, whole, as
  `LightningWeb.API.WorkflowsJSONAPI.workflow/2` builds every workflow.
  `include=members` puts its `project-memberships` there, with the `users`
  they join. `include=stats` puts a `project-stats` record there per project,
  with the project's id.

  `workflows` and `members` are loaded on the projects. What an include
  computes beside the page, today `stats`, comes in `computed`, keyed by include
  name and then project id (`Lightning.Projects.paginate_projects_for/3`).
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.JSONAPI

  alias Lightning.Projects.Environment
  alias LightningWeb.API.UserJSON
  alias LightningWeb.API.WorkflowsJSONAPI

  @fields ~w(name description color concurrency requires_mfa
             allow_support_access retention_policy history_retention_period
             dataclip_retention_period parent_id scheduled_deletion inserted_at
             updated_at)a

  def render(
        "index.json",
        %{
          page: page,
          include: include,
          computed: computed,
          filters: filters,
          conn: conn
        }
      ) do
    %{
      data:
        Enum.map(page.entries, &project_resource(&1, include, computed, conn)),
      included:
        included(
          for project <- page.entries,
              name <- include,
              do: included_for(project, name, computed)
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{project: project, conn: conn} = assigns) do
    include = Map.get(assigns, :include, [])
    computed = Map.get(assigns, :computed, %{})

    %{
      data: project_resource(project, include, computed, conn),
      included:
        included(for name <- include, do: included_for(project, name, computed)),
      links: %{self: project_url(conn, project)}
    }
  end

  defp project_resource(project, include, computed, conn) do
    project
    |> resource(conn)
    |> Map.put(
      :relationships,
      relationships(include, &related(project, &1, computed))
    )
  end

  defp project_url(conn, project), do: url(conn, ~p"/api/projects/#{project}")

  defp resource(project, conn) do
    %{
      type: "projects",
      relationships: %{},
      links: %{self: project_url(conn, project)},
      id: project.id,
      attributes: Map.put(Map.take(project, @fields), :env, env(project))
    }
  end

  # The environment its credentials resolve in, so a root project with no `env`
  # set reads "main", as it runs, and a sandbox without one reads null.
  defp env(project) do
    case Environment.fetch(project) do
      {:ok, env} -> env
      {:error, :environment_not_configured} -> nil
    end
  end

  defp related(%{workflows: workflows}, :workflows) when is_list(workflows),
    do: Enum.map(workflows, &WorkflowsJSONAPI.workflow(&1, []))

  defp related(%{project_users: project_users}, :members)
       when is_list(project_users),
       do: Enum.map(project_users, &membership/1)

  defp related(_project, _name), do: :not_loaded

  defp related(project, name, computed) when is_map_key(computed, name),
    do: computed_related(name, project.id, computed[name][project.id])

  defp related(project, name, _computed), do: related(project, name)

  # A project the caller may not open has no entry.
  defp computed_related(_name, _project_id, nil), do: :not_loaded

  defp computed_related(:stats, project_id, stats),
    do: project_stats(project_id, stats)

  defp included_for(project, name, computed) do
    case {related(project, name, computed), name} do
      {:not_loaded, _name} -> []
      {memberships, :members} -> memberships ++ member_users(project)
      {records, _name} -> List.wrap(records)
    end
  end

  defp project_stats(project_id, stats) do
    %{
      type: "project-stats",
      id: project_id,
      attributes:
        Map.take(stats, [
          :workflows_count,
          :collaborators_count,
          :last_updated_at
        ])
    }
  end

  defp member_users(project),
    do: Enum.map(project.project_users, &UserJSON.member(&1.user))

  @doc """
  A `project-memberships` resource object: the member's `role` in the project,
  and the project and user it joins. Abilities are left out: they are only ever
  the signed-in user's own, which `LightningWeb.API.MeJSON` adds.
  """
  def membership(project_user) do
    %{
      type: "project-memberships",
      id: project_user.id,
      attributes: %{role: project_user.role},
      relationships: %{
        project: %{data: %{type: "projects", id: project_user.project_id}},
        user: %{data: %{type: "users", id: project_user.user_id}}
      }
    }
  end
end
