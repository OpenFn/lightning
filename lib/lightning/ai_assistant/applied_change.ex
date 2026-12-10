defmodule Lightning.AiAssistant.AppliedChange do
  @moduledoc """
  A record of an AI assistant suggestion applied to a job or a workflow, with
  what it replaced, so the change can be reverted. A job's code keeps the body
  before and after. A workflow keeps its state before (`previous_state`, or
  `created_workflow` when the suggestion made it) and its `lock_version` after,
  to tell whether it has changed since. `reverted_at` is set once reverted.
  """
  use Lightning.Schema

  alias Lightning.Accounts.User
  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Workflow

  @type t :: %__MODULE__{}

  schema "ai_assistant_applications" do
    field :previous_body, :string
    field :applied_body, :string
    field :previous_state, :map
    field :created_workflow, :boolean, default: false
    field :applied_lock_version, :integer
    field :reverted_at, :utc_datetime_usec

    belongs_to :chat_session, ChatSession
    belongs_to :chat_message, ChatMessage
    belongs_to :user, User
    belongs_to :job, Job
    belongs_to :workflow, Workflow

    timestamps(type: :utc_datetime_usec)
  end
end
