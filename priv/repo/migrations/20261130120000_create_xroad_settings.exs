defmodule Lightning.Repo.Migrations.CreateXroadSettings do
  use Ecto.Migration

  # The instance's one X-Road setting: its Security Server and OpenFn's
  # client id there. `singleton` is always true and unique, so a second row
  # can't be written. The TLS key is encrypted like a credential's body.
  def change do
    create table(:xroad_settings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :singleton, :boolean, null: false, default: true
      add :security_server_url, :string, null: false
      add :instance, :string, null: false
      add :member_class, :string, null: false
      add :member_code, :string, null: false
      add :subsystem_code, :string, null: false
      add :member_name, :string, null: false
      add :tls_cert, :text
      add :tls_key, :binary
      add :last_seen_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:xroad_settings, [:singleton])

    create constraint(:xroad_settings, :xroad_settings_singleton, check: "singleton")
  end
end
