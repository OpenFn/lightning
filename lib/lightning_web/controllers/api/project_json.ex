defmodule LightningWeb.API.ProjectJSON do
  @moduledoc """
  The projects view, for every version: the versions differ only in what the
  list reads (`LightningWeb.API.Filters.projects/1`), since `2022-03-01`
  takes no `include` and so gets no relationships and nothing included.

  A single project's document links to the project, not to the request, since
  a `POST` names the collection.

  `include=workflows` puts each project's workflows in `included`, whole, as
  `LightningWeb.API.WorkflowsJSONAPI.workflow/2` builds every workflow.
  `include=members` puts its `project-memberships` there, with the `users`
  they join.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias Lightning.Projects.Environment
  alias LightningWeb.API.UserJSON
  alias LightningWeb.API.WorkflowsJSONAPI

  @fields ~w(name description requires_mfa retention_policy inserted_at updated_at)a

  def render("index.json", %{
        page: page,
        include: include,
        filters: filters,
        conn: conn
      }) do
    %{
      data:
        Enum.map(page.entries, fn project ->
          project
          |> resource(conn)
          |> Map.put(
            :relationships,
            relationships(include, &related(project, &1))
          )
        end),
      included:
        included(
          for project <- page.entries,
              name <- include,
              do: included_for(project, name)
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{project: project, conn: conn}) do
    %{
      data:
        put_in(
          resource(project, conn),
          [:attributes, :members],
          members(project)
        ),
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

  defp members(project) do
    Enum.map(project.project_users, &%{email: &1.user.email, role: &1.role})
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

  defp included_for(project, name) do
    case {related(project, name), name} do
      {:not_loaded, _name} -> []
      {memberships, :members} -> memberships ++ member_users(project)
      {records, _name} -> records
    end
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
