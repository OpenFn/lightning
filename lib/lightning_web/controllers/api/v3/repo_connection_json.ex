defmodule LightningWeb.API.V3.RepoConnectionJSON do
  @moduledoc """
  A project's GitHub repo connection as a `repo_connections` resource.

  `verified` and `problems` come from checking the repo on GitHub when the
  response is built. `last_synced_at` is when Lightning last started a sync to
  the branch, and `last_deployed_at` when the branch last deployed to the
  project; each is `null` until it first happens. The token Lightning keeps in
  the repo is never shown.
  """
  use LightningWeb, :verified_routes

  alias Lightning.VersionControl.ProjectRepoConnection

  def show(%{repo_connection: repo_connection, problems: problems, conn: conn}) do
    self =
      url(
        conn,
        ~p"/api/v3/projects/#{repo_connection.project_id}/repo_connection"
      )

    %{
      data: %{
        type: "repo_connections",
        id: repo_connection.id,
        attributes: %{
          repo: repo_connection.repo,
          branch: repo_connection.branch,
          github_installation_id: repo_connection.github_installation_id,
          config_path: ProjectRepoConnection.config_path(repo_connection),
          verified: problems == [],
          problems: problems,
          last_synced_at: repo_connection.last_synced_at,
          last_deployed_at: repo_connection.last_deployed_at,
          inserted_at: repo_connection.inserted_at,
          updated_at: repo_connection.updated_at
        },
        relationships: %{},
        links: %{self: self}
      },
      links: %{self: self}
    }
  end
end
