defmodule LightningWeb.API.AccountJSON do
  @moduledoc false

  alias Lightning.Accounts
  alias Lightning.VersionControl
  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(email first_name last_name role)a

  def show(%{user: user, session?: session?, conn: conn}) do
    attributes = Map.take(user, @fields)

    attributes =
      if session?, do: Map.merge(attributes, account(user)), else: attributes

    %{
      data: %{
        type: "users",
        id: user.id,
        attributes: attributes,
        links: %{self: Routes.api_user_url(conn, :show, user)}
      }
    }
  end

  defp account(user) do
    %{
      mfa_enabled: user.mfa_enabled,
      has_password: not is_nil(user.hashed_password),
      inserted_at: user.inserted_at,
      confirmed_at: user.confirmed_at,
      contact_preference: user.contact_preference,
      experimental_features: Accounts.experimental_features_enabled?(user),
      has_activity_in_projects: Accounts.has_activity_in_projects?(user),
      pending_email: Accounts.pending_email(user),
      github: github(user)
    }
  end

  defp github(%{github_oauth_token: nil}),
    do: %{connected: false, expires_at: nil}

  defp github(%{github_oauth_token: token}) do
    %{
      connected: VersionControl.oauth_token_valid?(token),
      expires_at: Map.get(token, "refresh_token_expires_at")
    }
  end

  def tokens(%{tokens: tokens}),
    do: %{data: Enum.map(tokens, &token_entry(&1, false))}

  def token(%{token: token, whole: whole}),
    do: %{data: token_entry(token, whole)}

  defp token_entry(token, whole) do
    %{
      id: token.id,
      token: if(whole, do: token.token, else: mask(token.token)),
      inserted_at: token.inserted_at,
      last_used_at: token.last_used_at
    }
  end

  defp mask(token) when byte_size(token) > 20,
    do: String.slice(token, 0, 5) <> "…" <> String.slice(token, -5, 5)

  defp mask(_short), do: "…"

  def mfa(%{enabled: enabled, backup_codes: codes}) do
    %{
      data: %{
        enabled: enabled,
        backup_codes:
          codes && Enum.map(codes, &%{code: &1.code, used_at: &1.used_at})
      }
    }
  end

  def mfa_setup(%{secret: secret, otpauth_uri: uri}),
    do: %{data: %{secret: secret, otpauth_uri: uri}}
end
