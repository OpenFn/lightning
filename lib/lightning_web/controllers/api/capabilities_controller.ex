defmodule LightningWeb.API.CapabilitiesController do
  @moduledoc """
  What this Lightning offers before anyone signs in, read at request time:
  which server it is, how people and programs may sign in, and whether it
  bills (`:billing_enabled`, which only the hosted build turns on) and takes
  sign-ups (`ALLOW_SIGNUP`). New in `2026-12-01`: an earlier version gets
  404.

  It takes no credentials and reads none, so it answers the same to anyone,
  and it says nothing about the caller or any record.
  """
  use LightningWeb, :controller

  import LightningWeb.API.Version, only: [sigil_V: 2, require_since: 2]

  alias Lightning.Accounts
  alias Lightning.AuthProviders

  plug :require_since, ~V[2026-12-01]

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params) do
    {:ok, handlers} = AuthProviders.get_handlers()

    render(conn, "show.json",
      conn: conn,
      capabilities: %{
        server: %{
          name: "lightning",
          version: to_string(Lightning.release().vsn),
          first_setup_required: Accounts.first_setup_required?()
        },
        auth_methods: %{
          cookie_session: true,
          personal_access_token: true,
          service_account: not is_nil(Lightning.Config.service_account()),
          mfa: true,
          single_sign_on: handlers != []
        },
        features: %{
          billing: Lightning.Config.check_flag?(:billing_enabled) == true,
          signup: Lightning.Config.check_flag?(:allow_signup) == true
        }
      }
    )
  end
end
