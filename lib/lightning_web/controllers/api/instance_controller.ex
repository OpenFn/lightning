defmodule LightningWeb.API.InstanceController do
  @moduledoc """
  `GET /api/instance`: what Lightning's own app needs to know before anyone
  signs in. It takes no token and answers anyone.

  - `needs_setup` is `true` while the instance has no superuser and first
    setup is allowed (it isn't when a service account is configured). While it
    is, the first account made with `POST /api/users` without a token becomes
    the superuser.
  - `allow_signup` says whether a visitor may sign up for an account.
  - `sign_in_providers` lists the external identity providers a person can
    sign in through, each with the `start_url` to send the browser to. It is
    empty when none is configured.
  - `url` is the instance's own base URL.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.AuthProviders

  def show(conn, _params) do
    {:ok, handlers} = AuthProviders.get_handlers()

    render(conn, :show,
      needs_setup: Accounts.needs_setup?(),
      allow_signup: Lightning.Config.check_flag?(:allow_signup),
      url: LightningWeb.Endpoint.url(),
      providers: handlers
    )
  end
end
