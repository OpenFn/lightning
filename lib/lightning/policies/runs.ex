defmodule Lightning.Policies.Runs do
  @moduledoc """
  The Bodyguard Policy module for running workflows through the API: starting
  a work order by hand, cancelling and retrying runs, reading a run's steps and
  dataclips, and naming a dataclip.

  These routes are for people. The service account is refused every action,
  on the part of the rule that needs no record, so it hears 403 whether or not
  the record exists.

    * `:read_run_details` (a run's steps, a dataclip's body) needs standing on
      the project, as `:access_project` does.
    * `:run_workflow` (start, cancel, retry) and `:name_dataclip` need the
      `:editor` role or above.

  Every action needs the `projects:write` grant, which a person always holds.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions :: :read_run_details | :run_workflow | :name_dataclip

  @editor_roles [:owner, :admin, :editor]
  @grant "projects:write"

  @spec authorize(actions(), Scope.t() | Scope.actor(), term()) ::
          Decision.answer()
  def authorize(_action, %Scope{} = scope, nil),
    do: Decision.instance(scope, nil, @grant, person?(scope))

  def authorize(action, %Scope{} = scope, subject),
    do:
      Decision.project(
        scope,
        subject,
        @grant,
        person?(scope) and judge(action, scope)
      )

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp person?(scope), do: not Scope.operator?(scope)

  defp judge(:read_run_details, scope), do: Scope.has_standing?(scope)

  defp judge(action, scope) when action in [:run_workflow, :name_dataclip],
    do: Scope.holds_role?(scope, @editor_roles)
end
