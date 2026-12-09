defmodule LightningWeb.API.ProjectJSON do
  @moduledoc """
  The v2 projects view. `LightningWeb.API.V3.ProjectJSON` builds v3's with
  `index/2` and `show/3`, giving its own URLs.
  """

  import LightningWeb.API.Helpers

  alias Lightning.Projects.Environment
  alias LightningWeb.API.UserJSON
  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(name description requires_mfa retention_policy inserted_at updated_at)a

  def render("index.json", assigns), do: index(assigns, &project_url/2)

  def render("show.json", %{conn: conn} = assigns),
    do: show(assigns, &project_url/2, self_url(conn))

  defp project_url(conn, project),
    do: Routes.api_project_url(conn, :show, project)

  @doc """
  A page of projects, each linked to by `project_url.(conn, project)`, with
  included workflows built by `workflow`: v2's carry their name only, v3's are
  `LightningWeb.API.V3.WorkflowJSON.workflow/2`, as its list has them.
  """
  def index(
        %{page: page, include: include, filters: filters, conn: conn},
        project_url,
        workflow \\ &workflow/1
      ) do
    %{
      data:
        Enum.map(page.entries, fn project ->
          %{
            resource(project, project_url.(conn, project))
            | relationships:
                relationships(include, &related(project, &1, workflow))
          }
        end),
      included:
        included(
          for project <- page.entries,
              name <- include,
              do: included_for(project, name, workflow)
        ),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  @doc """
  One project with its members, linked to by `project_url.(conn, project)`,
  in a document whose own link is `self`.
  """
  def show(%{project: project, conn: conn}, project_url, self) do
    %{
      data:
        put_in(
          resource(project, project_url.(conn, project)),
          [:attributes, :members],
          members(project)
        ),
      included: [],
      links: %{self: self}
    }
  end

  defp members(project) do
    Enum.map(project.project_users, &%{email: &1.user.email, role: &1.role})
  end

  defp resource(project, url) do
    %{
      type: "projects",
      relationships: %{},
      links: %{self: url},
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

  defp related(%{workflows: workflows}, :workflows, workflow)
       when is_list(workflows),
       do: Enum.map(workflows, workflow)

  defp related(%{project_users: project_users}, :members, _workflow)
       when is_list(project_users),
       do: Enum.map(project_users, &membership/1)

  defp related(_project, _name, _workflow), do: :not_loaded

  defp included_for(project, name, workflow) do
    case {related(project, name, workflow), name} do
      {:not_loaded, _name} -> []
      {memberships, :members} -> memberships ++ member_users(project)
      {records, _name} -> records
    end
  end

  defp member_users(project),
    do: Enum.map(project.project_users, &UserJSON.member(&1.user))

  defp workflow(workflow),
    do: %{
      type: "workflows",
      id: workflow.id,
      attributes: Map.take(workflow, [:name])
    }

  @doc """
  A `project-memberships` resource object: the member's `role` in the project,
  and the project and user it joins. Abilities are left out: they are only ever
  the signed-in user's own, which `LightningWeb.API.V3.MeJSON` adds.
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
