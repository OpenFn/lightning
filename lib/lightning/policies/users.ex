defmodule Lightning.Policies.Users do
  @moduledoc """
  The Bodyguard Policy module for users roles.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Credentials.OauthClient
  alias Lightning.Policies.Decision
  alias Lightning.Scope

  @type actions ::
          :access_admin_space
          | :edit_credential
          | :delete_credential
          | :delete_account
          | :read_users
          | :write_users
          | :read_own_account
          | :manage_auth_provider
          | :maintain_instance
          | :read_audit_events

  @spec authorize(actions(), User.t() | Scope.t(), any()) ::
          boolean() | {:error, Decision.insufficient_scope()}

  # Managing users is open to the service account and to superusers. Both are
  # facts about the caller alone, so the check made before any target decides
  # it.
  def authorize(action, %Scope{} = scope, _subject)
      when action in [:read_users, :write_users],
      do:
        Decision.instance(
          scope,
          nil,
          grant(action),
          Scope.operator?(scope) or scope.instance_role == :superuser
        )

  # Only a person has an account of their own, so anyone else is refused
  # whatever its token carries. No grant is named: a person holds every grant,
  # and naming one would only point the service account or a repo connection
  # at a grant that couldn't help it.
  def authorize(:read_own_account, %Scope{actor: actor}, _subject),
    do: match?(%User{}, actor)

  # The instance's sign-in provider is set up by a superuser, in person. The
  # service account isn't offered it, whatever its token carries, so no grant
  # is named.
  def authorize(:manage_auth_provider, %Scope{actor: actor}, _subject),
    do: match?(%User{role: :superuser}, actor)

  # The instance's maintenance page, for superusers alone: refreshing the
  # adaptor catalogue and its icons, and reading how usage is reported.
  def authorize(:maintain_instance, %Scope{actor: actor}, _subject),
    do: match?(%User{role: :superuser}, actor)

  # The instance's audit trail: superusers, and the service account with
  # `audit:read`.
  def authorize(:read_audit_events, %Scope{} = scope, _subject),
    do:
      Decision.instance(
        scope,
        nil,
        "audit:read",
        Scope.operator?(scope) or scope.instance_role == :superuser
      )

  def authorize(:access_admin_space, %User{role: role}, _params) do
    role in [:superuser]
  end

  # You can only delete an account if the id in the URL is matching your id
  def authorize(
        :delete_account,
        %User{} = authenticated_user,
        %User{} = account_user
      ) do
    authenticated_user.id == account_user.id
  end

  def authorize(:delete_api_token, %User{} = authenticated_user, token)
      when is_binary(token) do
    case Accounts.get_user_by_api_token(token) do
      %User{id: owner_id} -> authenticated_user.id == owner_id
      nil -> false
    end
  end

  def authorize(action, %User{} = authenticated_user, %OauthClient{} = client)
      when action in [:edit_credential, :delete_credential] do
    authenticated_user.id == client.user_id
  end

  defp grant(:read_users), do: "users:read"
  defp grant(:write_users), do: "users:write"
end
