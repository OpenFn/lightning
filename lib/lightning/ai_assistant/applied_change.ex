defmodule Lightning.AiAssistant.AppliedChange do
  @moduledoc """
  A record of an AI assistant suggestion applied to a job: the job's body
  before and after, so the change can be reverted. `reverted_at` is set once
  it has been.
  """
  use Lightning.Schema

  alias Lightning.Accounts.User
  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Workflows.Job

  @type t :: %__MODULE__{}

  schema "ai_assistant_applications" do
    field :previous_body, :string
    field :applied_body, :string
    field :reverted_at, :utc_datetime_usec

    belongs_to :chat_session, ChatSession
    belongs_to :chat_message, ChatMessage
    belongs_to :user, User
    belongs_to :job, Job

    timestamps(type: :utc_datetime_usec)
  end
end
