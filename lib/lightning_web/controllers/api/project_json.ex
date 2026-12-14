defmodule LightningWeb.API.ProjectJSON do
  @moduledoc """
  The v2 projects view. `LightningWeb.API.V3.ProjectJSON` builds v3's with
  `index/2` and `show/3`, giving its own URLs.
  """

  import LightningWeb.API.Helpers

  alias Lightning.Projects.Environment
  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(name description requires_mfa retention_policy inserted_at updated_at)a

  def render("index.json", assigns), do: index(assigns, &project_url/2)

  def render("show.json", %{conn: conn} = assigns),
    do: show(assigns, &project_url/2, self_url(conn))

  defp project_url(conn, project),
    do: Routes.api_project_url(conn, :show, project)

  @doc """
  A page of projects, each linked to by `project_url.(conn, project)`, with no
  relationships and nothing included: v2's list takes no `include`.
  `LightningWeb.API.V3.ProjectJSON` adds v3's.
  """
  def index(%{page: page, filters: filters, conn: conn}, project_url) do
    %{
      data: Enum.map(page.entries, &resource(&1, project_url.(conn, &1))),
      included: [],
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

  @doc """
  A `projects` resource object linked to by `url`, the one shape every
  response gives a project, with no relationships.
  """
  def resource(project, url) do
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
end
