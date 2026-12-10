defmodule LightningWeb.API.ConfirmationController do
  @moduledoc """
  `POST /api/confirmations`: sends the account confirmation email again.

  - Without a session, `{"email": "…"}` sends it to that account if it exists
    and is unconfirmed. It always answers 202, whatever else the object holds,
    so it can't be used to find accounts.
  - With a session token whose account is still unconfirmed (signed in, or
    shut out until it confirms), no body resends it to the account's address,
    and `{"email": "…"}` corrects a mistyped address: the confirmation goes to
    the new address, which replaces the old one once confirmed. Both answer
    202, 429 `too_many_requests` after three in 15 minutes (each has its own
    allowance), and 503 `service_unavailable` when the email can't be sent. A
    new address that is invalid, taken or unchanged is 422 `invalid`.
  - A confirmed account changing its address uses `PATCH /api/users/:id`
    instead, which needs a stepped-up session, so here it is 403 `forbidden`.

  A session that is still waiting for its MFA code counts as none.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.SessionToken

  action_fallback FallbackController

  # The confirmation mail limiter's window (`Lightning.Accounts`).
  @window_seconds 15 * 60

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      case SessionToken.read(conn) do
        {%{state: state, user: user}, conn}
        when state in [:signed_in, :confirmation_required] ->
          with :ok <- SessionToken.check_csrf(conn),
               :ok <- Errors.refuse(Request.unknown_keys(body, [], [:email])),
               do: for_session(conn, user, body)

        {_none, conn} ->
          by_email(conn, body)
      end
    end
  end

  defp for_session(_conn, %User{confirmed_at: %DateTime{}}, %{"email" => _}),
    do: {:error, :forbidden}

  defp for_session(conn, user, %{"email" => email}) do
    with :ok <- valid_new_email(user, email) do
      user |> Accounts.request_email_correction(email) |> answer(conn)
    end
  end

  defp for_session(conn, %User{confirmed_at: nil} = user, _body),
    do: user |> Accounts.remind_account_confirmation() |> answer(conn)

  defp for_session(conn, _confirmed, _body), do: accepted(conn)

  defp by_email(conn, %{"email" => email}) when is_binary(email) do
    with %User{} = user <- Accounts.get_user_by_email(email) do
      Accounts.deliver_user_confirmation_instructions(user)
    end

    accepted(conn)
  end

  # Without a session every answer is the same, whatever the body holds.
  defp by_email(conn, _body), do: accepted(conn)

  defp valid_new_email(user, email) do
    user
    |> User.email_changeset(%{"email" => email})
    |> Errors.from_changeset()
    |> Errors.refuse()
  end

  defp answer({:ok, _email}, conn), do: accepted(conn)

  defp answer({:error, :rate_limited}, _conn),
    do: {:error, {:rate_limited, @window_seconds}}

  defp answer({:error, _reason}, _conn), do: {:error, :service_unavailable}

  defp accepted(conn), do: send_resp(conn, 202, "")
end
