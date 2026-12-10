defmodule Lightning.Policies.Sandboxes do
  @moduledoc """
  The Bodyguard Policy module for sandbox project operations.

  Sandbox authorization mirrors regular projects: access is decided by the
  acting user's role on the project they're acting on (or the workspace
  root, where the cascade applies). `User.role` (`:user` / `:superuser`)
  is a user-type for global user-management screens; it is not a
  project-access bypass and has no effect on sandbox policy decisions, in
  line with `Lightning.Policies.ProjectUsers`.

  - Sandbox owners/admins can manage their own sandboxes
  - Root project owners/admins can manage any sandbox in their workspace
  - Editors (and above) on the parent project can provision sandboxes

  Every action except provisioning and merging acts on a sandbox, and a
  workspace root is not one. A root is refused before any role is considered,
  which is what keeps the root cascade from admitting the root itself.

  Destructive actions on a sandbox (delete, update, merge) are scoped to
  admin/owner on the sandbox itself (or the root cascade above). This
  matches the rest of Lightning, where destructive actions are admin/owner
  scoped, and it keeps the merge button on the sandboxes list aligned with
  the cleanup step that runs after merge submission (which calls
  `:delete_sandbox` and so requires admin/owner on the source).
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Accounts.User
  alias Lightning.Policies.Decision
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Scope

  @type actions ::
          :delete_sandbox
          | :update_sandbox
          | :provision_sandbox
          | :merge_sandbox
          | :cancel_scheduled_deletion

  # The only two actions whose subject is not the sandbox being acted on:
  # provisioning names the parent to build under, merging names the project to
  # merge into, and a workspace root is a legal value for both. Listing the
  # exceptions rather than the rule means a new action that nobody classifies is
  # refused on a root instead of admitted.
  @parent_subject_actions [:provision_sandbox, :merge_sandbox]

  # Actions the API asks with a `%Scope{}`, decided by `Decision.project/4`.
  #
  #   * `:list_sandboxes` - any member of the parent.
  #   * `:provision_sandbox` - editor or above on the parent, and a person:
  #     `Sandboxes.provision/3` makes the actor the sandbox's owner.
  #   * `:merge_sandbox` - on the target: editor or above, and a person.
  #   * `:manage_sandbox` - on a sandbox: its owner or admin, or the owner or
  #     admin of its root, and a person. Used to merge it as the source.
  #   * `:edit_project` - on a root, owner or admin as
  #     `ProjectUsers` `:edit_project`; on a sandbox, also the root's owners
  #     and admins.
  #   * `:schedule_deletion` - on a root, the owner (as `:delete_project`);
  #     on a sandbox, `:manage_sandbox`.
  @scope_actions [
    :list_sandboxes,
    :provision_sandbox,
    :merge_sandbox,
    :manage_sandbox,
    :edit_project,
    :schedule_deletion
  ]

  @type scope_actions ::
          :list_sandboxes
          | :provision_sandbox
          | :merge_sandbox
          | :manage_sandbox
          | :edit_project
          | :schedule_deletion

  @doc """
  Authorize sandbox operations based on the user's role on the project
  involved.

  ## Authorization Rules

  ### `:delete_sandbox`, `:update_sandbox` and `:cancel_scheduled_deletion`
  The subject must be a sandbox: a project with no parent is refused outright,
  whoever is asking. Beyond that the user must be one of:
  - Owner/admin of the sandbox itself
  - Owner/admin of the root project (workspace)

  ### `:provision_sandbox`
  User must be editor/admin/owner of the parent project they're creating
  the sandbox under.

  ### `:merge_sandbox`
  This check authorises the **target side** of a merge: the user must be
  editor/admin/owner on the target project (the project being merged
  *into*). The merge flow also requires admin/owner on the **source
  sandbox** itself, enforced by `manage_permissions/3` (button
  gate) and by the post-merge cleanup, which calls `:delete_sandbox`
  to retire the source and so requires admin/owner there.

  ### Support access
  No sandbox action honours it: every clause decides on `role` alone, so a
  support user with no membership row is refused even on a consenting project.
  Inherited behaviour, not a ruling.

  ## Parameters
  - `action` - The action being attempted
  - `user` - The user attempting the action
  - `project` - The sandbox project (for delete/update), parent project (for provision),
    or target project (for merge)
  """
  @spec authorize(actions() | scope_actions(), User.t() | Scope.t(), term()) ::
          boolean() | Decision.answer()

  # The API asks with a `%Scope{}`. These clauses come first so a Scope never
  # reaches the `%User{}` rules below.
  def authorize(:cancel_scheduled_deletion, %Scope{} = scope, subject),
    do:
      Decision.instance(
        scope,
        subject,
        "projects:write",
        subject == :before_target or
          judge_restore(scope, subject)
      )

  def authorize(action, %Scope{} = scope, subject)
      when action in @scope_actions,
      do:
        Decision.project(
          scope,
          subject,
          "projects:write",
          judge(action, scope, subject)
        )

  # Answered here rather than in each clause below, so no sandbox action can
  # forget it. A workspace root is not a sandbox, however the caller reached it.
  # Without this the root cascade admits the root itself: `root_of/1` on a root
  # returns the root, so a root admin resolves as admin "on the sandbox" and
  # inherits a capability that `:delete_project` reserves for owners.
  def authorize(action, %User{}, %Project{parent_id: nil})
      when action not in @parent_subject_actions,
      do: false

  def authorize(:provision_sandbox, %User{} = user, %Project{} = parent_project) do
    Scope.role_in?(user, parent_project, [:owner, :admin, :editor])
  end

  def authorize(:merge_sandbox, %User{} = user, %Project{} = target_project) do
    Scope.role_in?(user, target_project, [:owner, :admin, :editor])
  end

  # The root cascade is a role rule, not a bypass: a root owner/admin counts as
  # admin *on this sandbox*, so the sandbox still has to be operable. Refusing a
  # scheduled sandbox first keeps the cascade unreachable for it.
  #
  # Only this branch reads `role` off the Scope directly, so only it needs the
  # MFA fact spelled out; has_root_project_permission?/2 gets the same guard for
  # free from Scope.role_in?/3.
  def authorize(action, %User{} = user, %Project{} = sandbox)
      when action in [:delete_sandbox, :update_sandbox] do
    case Scope.fetch(user, sandbox) do
      {:ok,
       %Scope{role: role, mfa_satisfied?: mfa, scheduled_for_deletion?: false}} ->
        (role in [:owner, :admin] and mfa) or
          has_root_project_permission?(sandbox, user)

      _scheduled_or_missing ->
        false
    end
  end

  # Deliberately reads roles directly rather than through `Scope.role_in?/3`,
  # which refuses a project scheduled for deletion. This subject is scheduled by
  # definition, so that would make it impossible to restore. Same role rule as
  # :delete_sandbox.
  def authorize(:cancel_scheduled_deletion, %User{} = user, %Project{} = sandbox) do
    root_project = Projects.root_of(sandbox)

    Projects.get_project_user_role(user, sandbox) in [:owner, :admin] or
      Projects.get_project_user_role(user, root_project) in [:owner, :admin]
  end

  def authorize(_action, _user, _project), do: false

  @doc """
  Bulk manage check for multiple sandboxes, avoiding N+1 queries.

  Returns a map `sandbox_id => boolean()` where `true` means the user can
  perform the destructive actions the sandbox list offers on that row: they are
  an owner/admin on the sandbox itself, or an owner/admin on the root project
  (cascade). The workspace root is always `false`, which is what the list relies
  on to withhold edit, delete and merge from the root. Note this is the merge
  *source* side; `:merge_sandbox` authorises the target and a root is a legal
  target.

  Assumes `root_project.project_users` and each `sandbox.project_users`
  are preloaded (as ensured by `Projects.list_workspace_projects/2`).

  Reads those preloaded rows rather than resolving a `Scope`, so it does not
  hold the actor to the project's MFA requirement. Nothing reaches it that has
  not already been held to it: the list it feeds mounts
  `LightningWeb.Hooks.:project_scope`, which redirects an unenrolled member to
  `/mfa_required` before the page renders, and every action a `true` enables
  refuses on its own.
  """
  @spec manage_permissions([Project.t()], User.t(), Project.t()) ::
          %{binary() => boolean()}
  def manage_permissions(sandboxes, %User{} = user, root_project) do
    root_admin? = owner_or_admin?(root_project, user)

    # The list this feeds includes the workspace root, and the root is not a
    # sandbox, so it is never manageable through a sandbox action.
    Map.new(sandboxes, fn sandbox ->
      {sandbox.id,
       Project.sandbox?(sandbox) and
         (root_admin? or owner_or_admin?(sandbox, user))}
    end)
  end

  # Read from preloaded rows rather than the database, because this runs over a
  # whole workspace at once.
  defp owner_or_admin?(%Project{} = project, %User{id: user_id}) do
    Enum.any?(
      project.project_users,
      &(&1.user_id == user_id and &1.role in [:owner, :admin])
    )
  end

  # Rules over Scope facts. Decision has already checked the grant, standing,
  # MFA and deletion.
  defp judge(_action, _scope, :before_target), do: true

  defp judge(:list_sandboxes, scope, _subject), do: Scope.has_standing?(scope)

  defp judge(action, %Scope{actor: %User{}} = scope, _subject)
       when action in [:provision_sandbox, :merge_sandbox],
       do: Scope.holds_role?(scope, [:owner, :admin, :editor])

  defp judge(:manage_sandbox, %Scope{actor: %User{}} = scope, _subject),
    do: sandbox_admin?(scope)

  defp judge(
         :edit_project,
         %Scope{project: %Project{parent_id: nil}} = scope,
         _
       ),
       do: Scope.holds_role?(scope, [:owner, :admin])

  defp judge(:edit_project, scope, _subject),
    do: Scope.holds_role?(scope, [:owner, :admin]) or root_admin?(scope)

  defp judge(
         :schedule_deletion,
         %Scope{project: %Project{parent_id: nil}} = scope,
         _subject
       ),
       do: Scope.holds_role?(scope, [:owner])

  defp judge(:schedule_deletion, %Scope{actor: %User{}} = scope, _subject),
    do: sandbox_admin?(scope)

  defp judge(_action, _scope, _subject), do: false

  defp sandbox_admin?(%Scope{project: %Project{parent_id: nil}}), do: false

  defp sandbox_admin?(scope),
    do: scope.role in [:owner, :admin] or root_admin?(scope)

  defp root_admin?(%Scope{actor: %User{} = user, project: %Project{} = project}) do
    case Projects.root_of(project) do
      %Project{id: id} when id == project.id -> false
      root -> Scope.role_in?(user, root, [:owner, :admin])
    end
  end

  defp root_admin?(_scope), do: false

  # Restoring reads a project that is scheduled for deletion, which
  # `Decision.project/4` refuses, so the rule is whole here. A root can only
  # be restored by a superuser or the service account, since its members
  # lost access when it was scheduled. A sandbox by the same people who may
  # delete it, read from their rows directly as the `%User{}` clause does.
  defp judge_restore(%Scope{project: %Project{parent_id: nil}} = scope, _),
    do: Scope.instance_wide?(scope)

  defp judge_restore(
         %Scope{actor: %User{} = user, project: %Project{} = sandbox},
         _subject
       ),
       do: authorize(:cancel_scheduled_deletion, user, sandbox)

  defp judge_restore(_scope, _subject), do: false

  defp has_root_project_permission?(%Project{} = sandbox, %User{} = user) do
    root_project = Projects.root_of(sandbox)
    Scope.role_in?(user, root_project, [:owner, :admin])
  end
end
