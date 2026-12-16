defmodule LightningWeb.API.ProjectJSON do
  @moduledoc """
  The projects view, for every version.

  A single project's document links to the project, not to the request, since
  a `POST` names the collection.

  `include=workflows` puts each project's workflows in `included`, whole, as
  `LightningWeb.API.WorkflowsJSONAPI.workflow/2` builds every workflow.
  `include=members` puts its `project-memberships` there, with the `users`
  they join. `include=stats` puts a `project-stats` record there per project,
  with the project's id, from the `stats` map the controller passes beside the
  page (`Lightning.Projects.project_stats/2`).
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.JSONAPI

  alias Lightning.Projects.Environment
  alias LightningWeb.API.UserJSON
  alias LightningWeb.API.WorkflowsJSONAPI

  @fields ~w(name description requires_mfa retention_policy inserted_at updated_at)a

  def render(
        "index.json",
        %{
          page: page,
          include: include,
          filters: filters,
          conn: conn
        } = assigns
      ) do
    stats = Map.get(assigns, :stats)

    %{
      data:
        Enum.map(page.entries, fn project ->
          project
          |> resource(conn)
          |> Map.put(
            :relationships,
            relationships(include, &related(project, &1, stats))
          )
        end),
      included:
        included(
          for project <- page.entries,
              name <- include,
              do: included_for(project, name, stats)
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{project: project, conn: conn}) do
    %{
      data: resource(project, conn),
      included: [],
      links: %{self: project_url(conn, project)}
    }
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

  # Left out for a project the caller may not open, as `stats` has no entry.
  defp related(%{id: id}, :stats, %{} = stats) when is_map_key(stats, id),
    do: project_stats(id, stats[id])

  defp related(project, name, _stats), do: related(project, name)

  defp included_for(project, name, stats) do
    case {related(project, name, stats), name} do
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
