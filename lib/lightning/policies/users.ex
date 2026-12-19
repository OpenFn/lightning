defmodule Lightning.Policies.Users do
  @moduledoc """
  The Bodyguard Policy module for users roles.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserToken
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
          | :delete_api_token
          | :update_own_profile

  @spec authorize(actions(), User.t() | Scope.t(), any()) ::
          boolean() | {:error, Decision.insufficient_scope()}

  # `operator?` is a fact about the caller alone, so the check made before any
  # target decides it.
  def authorize(action, %Scope{} = scope, _subject)
      when action in [:read_users, :write_users],
      do: Decision.instance(scope, nil, grant(action), Scope.operator?(scope))

  # Only a person has an account of their own, so anyone else is refused
  # whatever its token carries. No grant is named: a person holds every grant,
  # and naming one would only point the service account or a repo connection
  # at a grant that couldn't help it.
  def authorize(action, %Scope{actor: actor}, _subject)
      when action in [:read_own_account, :update_own_profile],
      do: match?(%User{}, actor)

  # A person may revoke their own tokens. Before the lookup only the person
  # part can be decided; a token is theirs when it names them. Anything else,
  # nil (every token on the instance) included, is refused.
  def authorize(:delete_api_token, %Scope{actor: %User{}}, :before_target),
    do: true

  def authorize(
        :delete_api_token,
        %Scope{actor: %User{id: id}},
        %UserToken{user_id: owner_id}
      ),
      do: owner_id == id

  def authorize(:delete_api_token, %Scope{}, _subject), do: false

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
