defmodule LightningWeb.Plugs.CSRFProtectionWithFallback do
  @moduledoc """
  CSRF protection for browser requests that sends a stale HTML form back to
  where it came from, with a message, instead of showing a 403 page.

  It runs `Plug.CSRFProtection` unchanged. When a form submission fails the
  check, it redirects to the page the form was submitted from (taken from the
  referer, and only if that is on this site), or to `/users/log_in` when there
  is none. The most common cause is a form carrying a token from an earlier
  session: a cached log-in form re-submitted after pressing back, or a page
  left open in a tab while the user logged in again in another.

  Only HTML form submissions get the redirect. Anything else, such as the
  editor's JSON `fetch` calls, fails as before with
  `Plug.CSRFProtection.InvalidCSRFTokenError` (a 403), so scripts see an
  error rather than following a redirect to an HTML page.

  The failing request is still rejected and never reaches the router, so this
  changes only the response, not what is accepted.
  """
  import Phoenix.Controller, only: [put_flash: 3, redirect: 2]
  import Plug.Conn, only: [get_req_header: 2, halt: 1]

  @message "This form has expired. Please try again."
  @form_types ["application/x-www-form-urlencoded", "multipart/form-data"]

  def init(opts), do: Plug.CSRFProtection.init(opts)

  def call(conn, opts) do
    Plug.CSRFProtection.call(conn, opts)
  rescue
    error in Plug.CSRFProtection.InvalidCSRFTokenError ->
      if form_submission?(conn) do
        conn
        |> put_flash(:error, @message)
        |> redirect(to: return_path(conn))
        |> halt()
      else
        reraise error, __STACKTRACE__
      end
  end

  defp form_submission?(conn) do
    case get_req_header(conn, "content-type") do
      [content_type | _] ->
        content_type |> String.downcase() |> String.starts_with?(@form_types)

      [] ->
        false
    end
  end

  # The referer is client-supplied, so only its path and query are used, and
  # only when it names this host. Anything else goes to log in, which keeps
  # this from becoming an open redirect.
  defp return_path(conn) do
    with [referer | _] <- get_req_header(conn, "referer"),
         %URI{host: host, path: "/" <> _ = path} = uri <- URI.parse(referer),
         true <- host == conn.host do
      if uri.query, do: path <> "?" <> uri.query, else: path
    else
      _ -> "/users/log_in"
    end
  end
end
