defmodule Lightning.Repo.Migrations.CreatePromotionRequests do
  use Ecto.Migration

  def change do
    create table(:promotion_requests, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :sandbox_id,
          references(:projects, type: :binary_id, on_delete: :delete_all),
          null: false

      add :parent_id,
          references(:projects, type: :binary_id, on_delete: :delete_all),
          null: false

      add :created_by_id,
          references(:users, type: :binary_id, on_delete: :nilify_all)

      add :merged_by_id,
          references(:users, type: :binary_id, on_delete: :nilify_all)

      add :state, :string, null: false, default: "open"
      add :merged_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:promotion_requests, [:sandbox_id])
    create index(:promotion_requests, [:parent_id])
  end
end
