defmodule Lightning.Policies.AiSessions do
  @moduledoc """
  Who may use a project's AI assistant sessions.

    * `:access_ai_sessions` (list and read a project's sessions) is open to
      anyone with standing in the project, support users included, since every
      session in a project is shared with its collaborators.
    * `:use_ai_assistant` (start a session, send a message, retry one) is open
      to every project member, viewers included. A support user with no
      membership may read but not spend the project's AI allowance.
    * `:apply_ai_changes` (write a suggested change onto a job, or revert it)
      needs at least the `:editor` role, as editing a workflow does.

  Every action needs the `ai_sessions:write` grant. Only a session token
  reaches these actions (`LightningWeb.Plugs.RequireSessionToken`), and a
  person holds every grant, so the grant names the resource rather than
  narrowing anyone today.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions :: :access_ai_sessions | :use_ai_assistant | :apply_ai_changes

  @grant "ai_sessions:write"
  @member_roles [:owner, :admin, :editor, :viewer]
  @editor_roles [:owner, :admin, :editor]

  @spec authorize(actions(), Scope.t() | Scope.actor(), term()) ::
          Decision.answer()
  def authorize(action, %Scope{} = scope, subject),
    do: Decision.project(scope, subject, @grant, judge(action, scope))

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(:access_ai_sessions, scope), do: Scope.has_standing?(scope)

  defp judge(:use_ai_assistant, scope),
    do: Scope.holds_role?(scope, @member_roles)

  defp judge(:apply_ai_changes, scope),
    do: Scope.holds_role?(scope, @editor_roles)
end
