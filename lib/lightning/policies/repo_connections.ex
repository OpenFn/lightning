defmodule Lightning.Policies.RepoConnections do
  @moduledoc """
  Who may read, change and sync a project's GitHub repo connection through the
  API.

    * `:see_repo_connection`: any project member, or a support user on a
      project that allows support access.
    * `:write_repo_connection` (connect, reconnect, disconnect): owners and
      admins.
    * `:sync_repo_connection`: owners, admins and editors, or a support user
      with no membership row, as `:initiate_github_sync` allows in the app.

  Every action needs `projects:write`. Connecting and disconnecting write to
  GitHub as the person asking, and syncs are recorded against a person, so the
  service account is refused every action: it has no GitHub account and isn't
  a person.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions ::
          :see_repo_connection | :write_repo_connection | :sync_repo_connection

  @admin_roles [:owner, :admin]
  @editor_roles [:owner, :admin, :editor]

  @spec authorize(actions(), Scope.t() | Scope.actor(), term()) ::
          Decision.answer()
  def authorize(action, %Scope{} = scope, subject),
    do:
      Decision.project(
        scope,
        subject,
        "projects:write",
        not Scope.operator?(scope) and judge(action, scope)
      )

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(:see_repo_connection, scope), do: Scope.has_standing?(scope)

  defp judge(:write_repo_connection, scope),
    do: Scope.holds_role?(scope, @admin_roles)

  defp judge(:sync_repo_connection, scope),
    do:
      Scope.holds_role?(scope, @editor_roles) or
        (is_nil(scope.role) and scope.support?)
end
