defmodule Lightning.Policies.AiAssistant do
  @moduledoc """
  Who may use the AI assistant in a project.

  Any project member may read the project's chats, start one, send messages
  and retry them, viewers included, and so may a support user where the
  project allows support access (`:use_ai_assistant`). Applying the code the
  assistant suggests, or reverting it, changes a job, so it needs a role that
  may edit workflows (`:apply_ai_changes`).

  `Lightning.Policies.Decision` adds the token grant, MFA and the project's
  scheduled deletion. The grant is `projects:write`, which a person always
  holds; the API refuses every token but the web app's session before asking.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions :: :use_ai_assistant | :apply_ai_changes

  @spec actions() :: [actions()]
  def actions, do: [:use_ai_assistant, :apply_ai_changes]

  @spec authorize(actions(), Scope.t() | Scope.actor(), Scope.subject()) ::
          Decision.answer()
  def authorize(action, %Scope{} = scope, subject),
    do: Decision.project(scope, subject, "projects:write", judge(action, scope))

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(:use_ai_assistant, scope), do: Scope.has_standing?(scope)

  defp judge(:apply_ai_changes, scope), do: edit_role?(scope)

  defp judge(_action, _scope), do: false

  # The roles `Lightning.Policies.ProjectUsers` gives `:edit_workflow`: an
  # explicit row wins, and support access fills in only with no row at all.
  defp edit_role?(scope),
    do:
      Scope.holds_role?(scope, [:owner, :admin, :editor]) or
        (is_nil(scope.role) and scope.support?)
end
