defmodule LightningWeb.API.CapabilitiesController do
  @moduledoc """
  What this Lightning offers before anyone signs in, read from its config at
  request time: its version, and the ways onto it that its sign-in page shows.
  New in `2026-12-01`: an earlier version gets 404.

  It takes no credentials and reads none, so it answers the same to anyone,
  and it says nothing about the caller or any record.
  """
  use LightningWeb, :controller

  import LightningWeb.API.Version, only: [sigil_V: 2, require_since: 2]

  alias Lightning.AuthProviders
  alias LightningWeb.Plugs.FirstSetup

  plug :require_since, ~V[2026-12-01]

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params) do
    {:ok, handlers} = AuthProviders.get_handlers()

    render(conn, "show.json",
      conn: conn,
      capabilities: %{
        version: to_string(Application.spec(:lightning, :vsn)),
        signup_enabled: Lightning.Config.check_flag?(:allow_signup) == true,
        single_sign_on_enabled: handlers != [],
        first_setup_required: FirstSetup.required?()
      }
    )
  end
end
