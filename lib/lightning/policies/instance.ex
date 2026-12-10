defmodule Lightning.Policies.Instance do
  @moduledoc """
  Actions on the instance as a whole, open only to a superuser or the service
  account (`Lightning.Scope.instance_wide?/1`), each needing a token grant.

  None of them has a project to decide on, so each is decided through
  `Lightning.Policies.Decision.instance/4`: the token grant, then the rule. A
  project's scheduled deletion never refuses them, which is what lets
  `:cancel_project_deletion` reach a project being deleted.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Policies.Permissions
  alias Lightning.Scope

  # Open to a superuser or the service account, with this grant.
  @instance_wide %{
    cancel_project_deletion: "projects:write",
    list_all_collections: "collections:write",
    read_audit_events: "audit:read"
  }

  # Open only to a superuser's own token, like the instance settings pages in
  # the app. No grant is named: a person holds every grant, and naming one
  # would only point the service account at a grant that couldn't help it.
  @superuser_only [
    :manage_auth_provider,
    :refresh_adaptors,
    :read_instance_settings
  ]

  @type actions ::
          :cancel_project_deletion
          | :list_all_collections
          | :read_audit_events
          | :manage_auth_provider
          | :refresh_adaptors
          | :read_instance_settings

  @doc "Every action this policy decides."
  @spec actions() :: [actions()]
  def actions, do: Map.keys(@instance_wide) ++ @superuser_only

  @spec authorize(actions(), Scope.t() | Scope.actor(), any()) ::
          Decision.answer()
  def authorize(action, %Scope{} = scope, subject)
      when is_map_key(@instance_wide, action),
      do:
        Decision.instance(
          scope,
          if(subject == :before_target, do: subject),
          Map.fetch!(@instance_wide, action),
          Scope.instance_wide?(scope)
        )

  # A fact about the caller alone, so the check made before any target
  # decides it.
  def authorize(action, %Scope{instance_role: role}, _subject)
      when action in @superuser_only,
      do: role == :superuser

  def authorize(action, actor, subject),
    do: Permissions.for_actor(actor, subject, &authorize(action, &1, subject))
end
