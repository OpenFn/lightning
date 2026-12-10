defmodule Lightning.Repo.Migrations.AddSyncTimesToRepoConnections do
  use Ecto.Migration

  def change do
    alter table("project_repo_connections") do
      add :last_synced_at, :utc_datetime_usec
      add :last_deployed_at, :utc_datetime_usec
    end
  end
end
