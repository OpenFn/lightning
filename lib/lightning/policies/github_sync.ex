defmodule Lightning.Policies.GithubSync do
  @moduledoc """
  Who may read, connect, sync and disconnect a project's GitHub repo
  connection through the API.

    * `:read_repo_connection` - anyone with standing on the project.
    * `:sync_repo_connection` - owners, admins and editors, and a support user
      with no membership row, as `:initiate_github_sync` allows in the app.
    * `:write_repo_connection` - owners and admins, for connecting,
      reconnecting and disconnecting.

  Every action needs `projects:write`, and every action is for people only.
  Connecting and disconnecting write to the repo with the person's own GitHub
  token, and the routes acting for someone are documented as taking a
  personal access token, so the service account is refused even though it
  holds every project role. A repo connection's own token holds only
  `projects:provision` and is refused by the grant.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  @type actions ::
          :read_repo_connection | :sync_repo_connection | :write_repo_connection

  @admin_roles [:owner, :admin]
  @editor_roles [:owner, :admin, :editor]

  @spec authorize(actions(), Scope.t() | Scope.actor(), term()) ::
          Decision.answer()
  # The service account is refused before any project is looked up, since
  # the answer doesn't depend on the project.
  def authorize(_action, %Scope{} = scope, :before_target) do
    case Decision.project(scope, :before_target, "projects:write", true) do
      true -> not Scope.operator?(scope)
      refused -> refused
    end
  end

  def authorize(action, %Scope{} = scope, subject),
    do: Decision.project(scope, subject, "projects:write", judge(action, scope))

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))

  defp judge(action, scope) do
    not Scope.operator?(scope) and allowed?(action, scope)
  end

  defp allowed?(:read_repo_connection, scope), do: Scope.has_standing?(scope)

  defp allowed?(:sync_repo_connection, scope),
    do:
      Scope.holds_role?(scope, @editor_roles) or
        (is_nil(scope.role) and scope.support?)

  defp allowed?(:write_repo_connection, scope),
    do: Scope.holds_role?(scope, @admin_roles)
end
