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

      # A job's code suggestion sets the job; a workflow suggestion the
      # workflow.
      add :job_id, references(:jobs, type: :binary_id, on_delete: :delete_all)

      add :workflow_id,
          references(:workflows, type: :binary_id, on_delete: :delete_all)

      add :previous_body, :text
      add :applied_body, :text
      add :previous_state, :map
      add :created_workflow, :boolean, null: false, default: false
      add :applied_lock_version, :integer
      add :reverted_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:ai_assistant_applications, [:chat_session_id])
    create index(:ai_assistant_applications, [:chat_message_id])
  end
end
