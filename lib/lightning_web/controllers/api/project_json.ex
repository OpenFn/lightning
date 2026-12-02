defmodule LightningWeb.API.ProjectJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  alias Lightning.Projects.Environment
  alias LightningWeb.Router.Helpers, as: Routes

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
          %{
            resource(conn, project)
            | relationships: relationships(include, &related(project, &1))
          }
        end),
      included:
        included(
          for project <- page.entries,
              name <- include,
              do: brings(project, name)
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{project: project, conn: conn}) do
    %{
      data:
        put_in(
          resource(conn, project),
          [:attributes, :members],
          members(project)
        ),
      included: [],
      links: %{
        self: self_url(conn)
      }
    }
  end

  defp members(project) do
    Enum.map(project.project_users, &%{email: &1.user.email, role: &1.role})
  end

  defp resource(conn, project) do
    %{
      type: "projects",
      relationships: %{},
      links: %{self: Routes.api_project_url(conn, :show, project)},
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
    do: Enum.map(workflows, &workflow/1)

  defp related(%{project_users: project_users}, :members)
       when is_list(project_users),
       do: Enum.map(project_users, &membership/1)

  defp related(_project, _name), do: :not_loaded

  # What a relationship puts in `included`: its records, and each membership's
  # user.
  defp brings(project, name) do
    case related(project, name) do
      :not_loaded -> []
      records -> records ++ riders(project, name)
    end
  end

  defp riders(project, :members),
    do: Enum.map(project.project_users, &user(&1.user))

  defp riders(_project, _name), do: []

  defp workflow(workflow),
    do: %{
      type: "workflows",
      id: workflow.id,
      attributes: Map.take(workflow, [:name])
    }

  # Abilities are left out: they are only ever the signed-in user's own.
  defp membership(project_user) do
    %{
      type: "project-membership",
      id: project_user.id,
      attributes: %{role: project_user.role},
      relationships: %{
        project: %{data: %{type: "projects", id: project_user.project_id}},
        user: %{data: %{type: "users", id: project_user.user_id}}
      }
    }
  end

  # Names and email only: a user's `role` is the instance role, and would tell
  # members who the superusers are.
  defp user(user),
    do: %{
      type: "users",
      id: user.id,
      attributes: Map.take(user, [:first_name, :last_name, :email])
    }
end
