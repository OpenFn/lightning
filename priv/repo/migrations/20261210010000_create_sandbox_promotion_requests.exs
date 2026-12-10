defmodule Lightning.Repo.Migrations.CreateSandboxPromotionRequests do
  use Ecto.Migration

  def change do
    create table(:sandbox_promotion_requests, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :sandbox_id, references(:projects, type: :binary_id, on_delete: :delete_all),
        null: false

      add :target_project_id,
          references(:projects, type: :binary_id, on_delete: :delete_all),
          null: false

      add :created_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :merged_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :state, :string, null: false, default: "open"
      add :changes, :map, null: false, default: fragment("'[]'::jsonb")
      add :merged_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:sandbox_promotion_requests, [:sandbox_id])
    create index(:sandbox_promotion_requests, [:target_project_id])
  end
end
