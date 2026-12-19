defmodule LightningWeb.API.CapabilitiesController do
  @moduledoc """
  What this Lightning offers before anyone signs in. Takes no credentials.
  """
  use LightningWeb, :controller

  import LightningWeb.API.Version, only: [sigil_V: 2, require_since: 2]

  alias Lightning.Accounts

  plug :require_since, ~V[2026-12-01]

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params) do
    render(conn, "show.json",
      conn: conn,
      capabilities: %{
        server: %{
          version: Lightning.release().vsn,
          first_setup_required: Accounts.first_setup_required?()
        },
        auth_methods: %{
          cookie_session: true,
          personal_access_token: true,
          service_account: !is_nil(Lightning.Config.service_account()),
          mfa: true
        },
        features: %{
          billing: Lightning.Config.check_flag?(:billing_enabled) == true,
          signup: Lightning.Config.check_flag?(:allow_signup) == true
        }
      }
    )
  end
end
