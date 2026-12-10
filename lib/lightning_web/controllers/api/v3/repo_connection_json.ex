defmodule LightningWeb.API.V3.RepoConnectionJSON do
  @moduledoc """
  The v3 view of a project's GitHub repo connection. The token Lightning
  stores in the repo is never shown.

  `verified` and `problems` come from checking the repo on GitHub when the
  request is answered. `last_synced_to_github_at` is when Lightning last
  started a sync that commits the project to the branch;
  `last_deployed_from_github_at` is when the branch last deployed to the
  project. Each is `null` until it first happens.
  """
  use LightningWeb, :verified_routes

  alias Lightning.VersionControl.ProjectRepoConnection

  def render("show.json", %{
        conn: conn,
        repo_connection: repo_connection,
        problems: problems
      }) do
    self =
      url(
        conn,
        ~p"/api/v3/projects/#{repo_connection.project_id}/repo_connection"
      )

    %{
      data: %{
        type: "repo-connections",
        id: repo_connection.id,
        attributes: %{
          repo: repo_connection.repo,
          branch: repo_connection.branch,
          github_installation_id: repo_connection.github_installation_id,
          config_path: ProjectRepoConnection.config_path(repo_connection),
          verified: problems == [],
          problems: Enum.map(problems, &Atom.to_string/1),
          last_synced_to_github_at: repo_connection.last_synced_to_github_at,
          last_deployed_from_github_at:
            repo_connection.last_deployed_from_github_at,
          inserted_at: repo_connection.inserted_at,
          updated_at: repo_connection.updated_at
        },
        relationships: %{
          project: %{data: %{type: "projects", id: repo_connection.project_id}}
        },
        links: %{self: self}
      }
    }
  end
end
