defmodule Lightning.Repo.Migrations.CreateAiAssistantApplications do
  use Ecto.Migration

  def change do
    create table(:ai_assistant_applications, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :chat_session_id,
          references(:ai_chat_sessions, type: :binary_id, on_delete: :delete_all),
          null: false

      add :chat_message_id,
          references(:ai_chat_messages, type: :binary_id, on_delete: :delete_all),
          null: false

      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      add :job_id, references(:jobs, type: :binary_id, on_delete: :delete_all), null: false

      add :previous_body, :text, null: false
      add :applied_body, :text, null: false
      add :reverted_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:ai_assistant_applications, [:chat_session_id])
    create index(:ai_assistant_applications, [:chat_message_id])
  end
end
