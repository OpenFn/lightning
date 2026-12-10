defmodule LightningWeb.API.V3.AccountJSON do
  @moduledoc """
  The documents a person gets back when managing their own account: their own
  `users` document (as `GET /api/v3/me` gives it), a new
  `personal-access-tokens` resource with the whole token, their MFA settings,
  their GitHub connection, and a confirmation.
  """
  alias Lightning.Accounts.UserToken
  alias LightningWeb.API.V3.MeJSON

  def me(%{user: user, conn: conn}),
    do: MeJSON.render("show.json", %{user: user, conn: conn})

  # The only time the whole token is ever sent.
  def token(%{token: %UserToken{context: "api"} = token}) do
    %{
      data: %{
        type: "personal-access-tokens",
        id: token.id,
        attributes: %{
          token: token.token,
          inserted_at: token.inserted_at,
          last_used_at: token.last_used_at
        }
      }
    }
  end

  def mfa(%{user: user, backup_codes: codes}) do
    %{
      data: %{
        type: "mfa-settings",
        id: user.id,
        attributes: %{
          enabled: user.mfa_enabled,
          backup_codes:
            codes &&
              Enum.map(codes, &%{code: &1.code, used_at: &1.used_at})
        }
      }
    }
  end

  def mfa_setup(%{secret: secret, otpauth_uri: uri}),
    do: %{data: %{secret: secret, otpauth_uri: uri}}

  def github(%{user: user, connect_url: connect_url}) do
    %{
      data: %{
        connected: not is_nil(user.github_oauth_token),
        connect_url: connect_url
      }
    }
  end

  def confirmation(%{confirmed: confirmed}), do: %{data: %{confirmed: confirmed}}
end
