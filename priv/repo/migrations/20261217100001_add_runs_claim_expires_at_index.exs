defmodule Lightning.Repo.Migrations.AddRunsClaimExpiresAtIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:runs, [:claim_expires_at],
             concurrently: true,
             where: "state = 'claimed' AND claim_expires_at IS NOT NULL"
           )
  end
end
