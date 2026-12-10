defmodule Lightning.Repo.Migrations.AddLastSyncedToProjectRepoConnections do
  use Ecto.Migration

  def change do
    alter table(:project_repo_connections) do
      # When Lightning last started a sync that commits the project to the
      # branch, and when the repo last deployed the branch to the project.
      add :last_synced_to_github_at, :utc_datetime_usec
      add :last_deployed_from_github_at, :utc_datetime_usec
    end
  end
end
