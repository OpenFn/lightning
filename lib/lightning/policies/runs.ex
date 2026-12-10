defmodule Lightning.Policies.Runs do
  @moduledoc """
  The Bodyguard Policy module for running workflows through the API: starting
  a work order by hand, cancelling and retrying runs, reading a run's steps and
  dataclips, and naming a dataclip.

  Every action needs the `projects:write` grant, and every action is for
  people only: the service account, which counts as holding every project
  role, is refused in the rule.

    * `:read_run_data` (a run's steps, a dataclip and its body) is allowed for
      anyone with standing on the project, as `:access_project` is.
    * `:run_workflow` (start, cancel, retry) and `:name_dataclip` need the
      editor role or above, or support access with no membership row, as the
      editor actions of `Lightning.Policies.ProjectUsers` do.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions :: :read_run_data | :run_workflow | :name_dataclip

  @editor_roles [:owner, :admin, :editor]
  @grant "projects:write"

  @doc "Every action this policy decides."
  @spec actions() :: [actions()]
  def actions, do: [:read_run_data, :run_workflow, :name_dataclip]

  @spec authorize(actions(), Scope.t() | Scope.actor(), Scope.subject()) ::
          Decision.answer()
  # The service account is refused before any record is looked up, so it hears
  # 403 whether or not the id names one. A missing grant still answers first.
  def authorize(_action, %Scope{} = scope, :before_target) do
    case Decision.project(scope, :before_target, @grant, false) do
      true -> not Scope.operator?(scope)
      refused -> refused
    end
  end

  def authorize(action, %Scope{} = scope, subject),
    do: Decision.project(scope, subject, @grant, judge(action, scope))

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(action, scope) do
    not Scope.operator?(scope) and allowed?(action, scope)
  end

  defp allowed?(:read_run_data, scope), do: Scope.has_standing?(scope)

  defp allowed?(action, scope) when action in [:run_workflow, :name_dataclip],
    do:
      Scope.holds_role?(scope, @editor_roles) or
        (is_nil(scope.role) and scope.support?)
end
