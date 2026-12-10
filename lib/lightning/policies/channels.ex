defmodule Lightning.Policies.Channels do
  @moduledoc """
  The Bodyguard Policy module for a project's channels and their request log,
  as the API reaches them.

    * `:access_channels` (reading channels and their recorded requests) is
      allowed for anyone with standing on the project, viewers and support
      users included.
    * `:write_channel` (creating, replacing and deleting a channel) needs the
      `:editor` role or above, or support access with no membership row, as
      `:create_channel` does in `Lightning.Policies.ProjectUsers`.

  Both need the `projects:write` grant. Channel writes are audited against a
  person, so the service account is refused both: its token holds no person
  to record.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions :: :access_channels | :write_channel

  @editor_roles [:owner, :admin, :editor]

  @spec authorize(actions(), Scope.t() | Scope.actor(), Scope.subject()) ::
          Decision.answer()
  def authorize(action, %Scope{} = scope, subject),
    do: Decision.project(scope, subject, "projects:write", judge(action, scope))

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(_action, scope) when scope.instance_role == :operator, do: false

  defp judge(:access_channels, scope), do: Scope.has_standing?(scope)

  defp judge(:write_channel, scope),
    do:
      Scope.holds_role?(scope, @editor_roles) or
        (is_nil(scope.role) and scope.support?)
end
