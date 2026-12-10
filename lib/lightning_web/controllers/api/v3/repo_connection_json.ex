defmodule LightningWeb.API.V3.RepoConnectionJSON do
  @moduledoc """
  A project's GitHub repo connection, as a `repo_connections` resource.

  `verified` and `problems` come from checking the repo on GitHub. A problem
  is one of `missing_pull_yml`, `missing_deploy_yml`, `missing_config`,
  `missing_api_secret`, or `github_unreachable` when GitHub couldn't be
  asked. `last_synced_at` is when Lightning last started a sync to the
  branch, and `last_deployed_at` when the repo last deployed the branch to
  the project; each is `null` until it first happens. The token Lightning
  stores in the repo is never shown.
  """
  use LightningWeb, :verified_routes

  alias Lightning.VersionControl.ProjectRepoConnection

  def show(%{conn: conn, repo_connection: repo_connection, problems: problems}) do
    %{data: repo_connection(conn, repo_connection, problems)}
  end

  @spec repo_connection(Plug.Conn.t(), ProjectRepoConnection.t(), [atom()]) ::
          map()
  def repo_connection(conn, %ProjectRepoConnection{} = rc, problems) do
    %{
      type: "repo_connections",
      id: rc.id,
      attributes: %{
        repo: rc.repo,
        branch: rc.branch,
        github_installation_id: rc.github_installation_id,
        config_path: ProjectRepoConnection.config_path(rc),
        verified: problems == [],
        problems: Enum.map(problems, &Atom.to_string/1),
        last_synced_at: rc.last_synced_at,
        last_deployed_at: rc.last_deployed_at,
        inserted_at: rc.inserted_at,
        updated_at: rc.updated_at
      },
      relationships: %{},
      links: %{
        self: url(conn, ~p"/api/v3/projects/#{rc.project_id}/repo_connection")
      }
    }
  end
end
