defmodule LightningWeb.API.ConfirmationController do
  @moduledoc """
  The links Lightning emails to confirm something, for Lightning's own app.

  `POST /api/confirmations` sends the account confirmation email again. With
  `{"email": "…"}` it always answers 202 with no body, so it can't be used to
  find accounts. Without an email it needs the session token of a person who
  is signed in or shut out pending confirmation (with its `x-csrf-token`), and
  answers 202 when the email is sent, 429 `too_many_requests` after three in
  15 minutes for the account, and 503 `service_unavailable` when it can't be
  sent. An account that is already confirmed is sent nothing and answers 202.
  Without either, 401 `unauthenticated`.

  `PUT /api/confirmations/:token` takes the session token of the person the
  link was sent to (signed in, or shut out pending confirmation, so a locked
  out account can still confirm) and its `x-csrf-token`. It confirms what the
  token is for: the account, a new email address, or a credential transfer,
  and answers 200 with `{"data": {"confirmed": "account" | "email" |
  "credential_transfer"}}`. A used, expired or unknown token, or one sent to
  someone else, is 404 `not_found`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Auth
  alias LightningWeb.SessionToken

  action_fallback FallbackController

  @confirming_states [:signed_in, :confirmation_required]

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      case body do
        %{"email" => email} when is_binary(email) ->
          resend_to_email(email)
          send_resp(conn, 202, "")

        _no_email ->
          with {:ok, user, _conn} <- confirming_session(conn) do
            resend(conn, user)
          end
      end
    end
  end

  def update(conn, %{"token" => token}) do
    with {:ok, user, conn} <- confirming_session(conn),
         {:ok, kind} <- confirm(token, user) do
      json(conn, %{data: %{confirmed: kind}})
    end
  end

  defp confirming_session(conn) do
    case SessionToken.read(conn) do
      {%{state: state, user: user}, conn} when state in @confirming_states ->
        with :ok <- SessionToken.check_csrf(conn), do: {:ok, user, conn}

      _none ->
        {:error, Auth.session_problem(:unauthenticated)}
    end
  end

  defp resend_to_email(email) do
    case Accounts.get_user_by_email(email) do
      %User{} = user -> Accounts.deliver_user_confirmation_instructions(user)
      nil -> :ok
    end
  end

  defp resend(conn, %User{confirmed_at: confirmed_at})
       when not is_nil(confirmed_at),
       do: send_resp(conn, 202, "")

  defp resend(conn, user) do
    case Accounts.remind_account_confirmation(user) do
      {:ok, _email} -> send_resp(conn, 202, "")
      {:error, :rate_limited} -> {:error, Problem.new(:too_many_requests)}
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end

  # The tokens don't say what they are for, so each kind is tried in turn.
  defp confirm(token, user) do
    cond do
      own_account_token?(token, user) and
          match?({:ok, _}, Accounts.confirm_user(token)) ->
        {:ok, "account"}

      match?({:ok, _}, Accounts.update_user_email(user, token)) ->
        {:ok, "email"}

      match?({:ok, _}, Lightning.Credentials.confirm_transfer(token, user)) ->
        {:ok, "credential_transfer"}

      true ->
        {:error, :not_found}
    end
  end

  defp own_account_token?(token, user) do
    case Accounts.get_user_by_confirmation_token(token) do
      %User{id: id} -> id == user.id
      nil -> false
    end
  end
end
