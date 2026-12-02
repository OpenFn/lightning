defmodule LightningWeb.Plugs.CSRFProtectionWithFallback do
  @moduledoc """
  CSRF protection for browser requests that sends a stale form back to the
  log-in page instead of a 403 page.

  It runs `Plug.CSRFProtection` unchanged. When a request fails the check, it
  redirects to `/users/log_in` with a flash asking the user to try again. The
  most common cause is a form submitted with a token from an earlier session:
  a cached log-in form re-submitted after pressing back, or a second tab
  opened before the user logged in on the first.

  The failing request is still rejected and never reaches the router, so this
  changes only the response, not what is accepted.
  """
  import Phoenix.Controller, only: [put_flash: 3, redirect: 2]
  import Plug.Conn, only: [halt: 1]

  @message "Your session expired. Please try again."

  def init(opts), do: Plug.CSRFProtection.init(opts)

  def call(conn, opts) do
    Plug.CSRFProtection.call(conn, opts)
  rescue
    Plug.CSRFProtection.InvalidCSRFTokenError ->
      conn
      |> put_flash(:error, @message)
      |> redirect(to: "/users/log_in")
      |> halt()
  end
end
