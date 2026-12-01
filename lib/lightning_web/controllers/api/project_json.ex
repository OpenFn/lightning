defmodule LightningWeb.API.ProjectJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(name description inserted_at updated_at)a
  @user_fields ~w(first_name last_name email)a

  def render("index.json", %{
        page: page,
        include: include,
        filters: filters,
        conn: conn
      }) do
    %{
      data:
        Enum.map(page.entries, fn project ->
          conn
          |> resource(project)
          |> Map.put(:relationships, relationships(project, include))
        end),
      included: included(page.entries, include),
      meta: %{
        total_entries: page.total_entries,
        total_pages: page.total_pages,
        page_number: page.page_number,
        page_size: page.page_size
      },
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
      attributes: Map.take(project, @fields)
    }
  end

  defp relationships(project, include) do
    Map.new(include, fn name ->
      {name, %{data: Enum.map(related(project, name), &identifier/1)}}
    end)
  end

  defp identifier({:workflows, workflow}),
    do: %{type: "workflows", id: workflow.id}

  defp identifier({:members, project_user}),
    do: %{type: "project-memberships", id: project_user.id}

  # A membership and its user. The user is the same record however many
  # projects share them, so `uniq` keeps one. Abilities are left out: they
  # are only ever the signed-in user's own.
  defp included(projects, include) do
    for project <- projects,
        name <- include,
        related <- related(project, name),
        record <- included_records(related),
        uniq: true,
        do: record
  end

  defp included_records({:workflows, workflow}),
    do: [
      %{
        type: "workflows",
        id: workflow.id,
        attributes: Map.take(workflow, [:name])
      }
    ]

  defp included_records({:members, %{user: user} = project_user}),
    do: [
      %{
        type: "project-memberships",
        id: project_user.id,
        attributes: %{role: project_user.role},
        relationships: %{
          project: %{data: %{type: "projects", id: project_user.project_id}},
          user: %{data: %{type: "users", id: user.id}}
        }
      },
      %{type: "users", id: user.id, attributes: Map.take(user, @user_fields)}
    ]

  defp related(project, :workflows),
    do: Enum.map(project.workflows, &{:workflows, &1})

  defp related(project, :members),
    do: Enum.map(project.project_users, &{:members, &1})
end
