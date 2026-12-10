defmodule LightningWeb.API.V3.ProjectJSON do
  @moduledoc """
  The v3 projects view: v2's documents, with every project linked at its
  `/api/v3` URL, and the list's `include`, which v2 doesn't take. A single
  project's document links to the project, not to the request, since a `POST`
  names the collection.

  `include=workflows` puts each project's workflows in `included`, whole, as
  `LightningWeb.API.V3.WorkflowJSON.workflow/2` builds every workflow.
  `include=members` puts its `project-memberships` there, with the `users`
  they join.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.API.UserJSON
  alias LightningWeb.API.V3.WorkflowJSON

  def render("index.json", %{page: page, include: include} = assigns) do
    document = ProjectJSON.index(assigns, &project_url/2)

    %{
      document
      | data:
          Enum.zip_with(document.data, page.entries, fn resource, project ->
            %{
              resource
              | relationships: relationships(include, &related(project, &1))
            }
          end),
        included:
          included(
            for project <- page.entries,
                name <- include,
                do: included_for(project, name)
          )
    }
  end

  def render("promotion.json", %{sandbox: sandbox, changes: changes}) do
    workflows = fn list ->
      Enum.map(list, &%{type: "workflows", id: &1.id, name: &1.name})
    end

    %{
      data: %{
        type: "promotions",
        attributes: %{
          added: workflows.(changes.added),
          changed: workflows.(changes.changed),
          removed: workflows.(changes.removed)
        },
        relationships: %{
          source: %{data: %{type: "projects", id: sandbox.id}},
          target: %{data: %{type: "projects", id: sandbox.parent_id}}
        }
      }
    }
  end

  def render("show.json", %{conn: conn, project: project} = assigns),
    do: ProjectJSON.show(assigns, &project_url/2, project_url(conn, project))

  defp project_url(conn, project), do: url(conn, ~p"/api/v3/projects/#{project}")

  defp related(%{workflows: workflows}, :workflows) when is_list(workflows),
    do: Enum.map(workflows, &WorkflowJSON.workflow(&1, []))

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
