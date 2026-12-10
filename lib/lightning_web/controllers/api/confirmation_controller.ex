defmodule LightningWeb.API.ConfirmationController do
  @moduledoc """
  The links Lightning emails to confirm an account, a new email address, or a
  credential transfer.

  `POST /api/confirmations` sends the account confirmation email again. With a
  session token (signed in, or shut out until the account is confirmed) it
  takes no body and sends it to the session's person: 202 when it is sent, or
  when the account is already confirmed and nothing needs sending, 429
  `too_many_requests` after three in 15 minutes, and 503
  `service_unavailable` when it can't be sent. Without one it takes
  `{"email": "…"}` and always answers 202, so it can't be used to find
  accounts. Both are limited per account.

  `PUT /api/confirmations/:token` takes the session token of the person the
  link was sent to, signed in or shut out pending confirmation, and no body.
  It confirms what the token is for and answers 200 with
  `{"data": {"confirmed": kind}}`, where kind is `account`, `email` or
  `credential_transfer`. A token that is used, expired, unknown or sent to
  someone else answers 404 `not_found`. Without a session it is 401
  `unauthenticated`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Credentials
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Auth
  alias LightningWeb.SessionToken

  action_fallback FallbackController

  @confirmable [:signed_in, :confirmation_required]

  def create(conn, _params) do
    case SessionToken.read(conn) do
      {%{state: state, user: user}, conn} when state in @confirmable ->
        with :ok <- SessionToken.check_csrf(conn),
             :ok <- Request.check_object(conn.body_params),
             :ok <- Errors.refuse(Request.unknown_keys(conn.body_params, [], [])),
             :ok <- remind(user) do
          send_resp(conn, 202, "")
        end

      {_no_session, conn} ->
        with :ok <- Request.check_object(conn.body_params),
             {:ok, email} <- email(conn.body_params) do
          case Accounts.get_user_by_email(email) do
            %User{} = user ->
              Accounts.deliver_user_confirmation_instructions(user)

            nil ->
              :ok
          end

          send_resp(conn, 202, "")
        end
    end
  end

  def update(conn, %{"token" => token}) do
    case SessionToken.read(conn) do
      {%{state: state, user: user}, conn} when state in @confirmable ->
        with :ok <- SessionToken.check_csrf(conn),
             {:ok, kind} <- confirm(token, user) do
          json(conn, %{data: %{confirmed: kind}})
        end

      {_no_session, _conn} ->
        {:error, Auth.session_problem(:unauthenticated)}
    end
  end

  defp remind(%User{confirmed_at: %DateTime{}}), do: :ok

  defp remind(user) do
    case Accounts.remind_account_confirmation(user) do
      {:ok, _email} -> :ok
      {:error, :rate_limited} -> {:error, Problem.new(:too_many_requests)}
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end

  # The tokens don't say what they are for, so each kind is tried in turn.
  # Only the person a token was sent to can use it.
  defp confirm(token, user) do
    cond do
      own_account_token?(token, user) and
          match?({:ok, _user}, Accounts.confirm_user(token)) ->
        {:ok, "account"}

      match?({:ok, _user}, Accounts.update_user_email(user, token)) ->
        {:ok, "email"}

      match?({:ok, _credential}, Credentials.confirm_transfer(token, user)) ->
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

  defp email(body) do
    changeset =
      {%{}, %{email: :string}}
      |> Ecto.Changeset.cast(body, [:email])
      |> Ecto.Changeset.validate_required(:email)

    case Request.unknown_keys(body, [], [:email]) ++
           Errors.from_changeset(changeset) do
      [] -> {:ok, Ecto.Changeset.get_field(changeset, :email)}
      entries -> Errors.refuse(entries)
    end
  end
end
