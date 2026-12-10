defmodule LightningWeb.API.ConfirmationController do
  @moduledoc """
  The links Lightning emails to confirm something: a new account, a new email
  address or a credential transfer.

  `POST /api/confirmations` sends the account confirmation email again. With
  `{"email": "…"}` it takes no token and always answers 202 with no body,
  whether or not the account exists, is confirmed already or has hit the
  limit, so it can't be used to find accounts. With no body, it resends to the
  person signed in with the session token, including one shut out until they
  confirm: 202 when the email is sent (or the account is already confirmed,
  when there is nothing to send), 429 `too_many_requests` after three in 15
  minutes, and 503 `service_unavailable` when it can't be sent. Both are
  limited per account (`Lightning.Accounts.remind_account_confirmation/1`).
  Without a session and without an `email` it is 422 `invalid`.

  `PUT /api/confirmations/:token` takes the session token of the person the
  link was sent to, and no body. It answers 200 with
  `{"data": {"confirmed": kind}}`, where `kind` is `account`, `email` or
  `credential_transfer`. A person shut out until they confirm may only confirm
  their account. A used, expired or unknown token, or one sent to someone
  else, is 404 `not_found`. Without a usable session it is 401
  `unauthenticated`, with `WWW-Authenticate: Session realm="Lightning"`.

  Writes that ride on a session need its `x-csrf-token`.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts
  alias Lightning.Credentials
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Auth
  alias LightningWeb.SessionToken

  action_fallback FallbackController

  @confirming [:signed_in, :confirmation_required]

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      case {map_size(body), SessionToken.read(conn)} do
        {0, {%{state: state, user: user}, conn}} when state in @confirming ->
          with :ok <- SessionToken.check_csrf(conn),
               :ok <- remind(user),
               do: send_resp(conn, 202, "")

        _by_email ->
          with {:ok, email} <- read_email(body) do
            send_by_email(email)
            send_resp(conn, 202, "")
          end
      end
    end
  end

  def update(conn, %{"token" => token}) do
    case SessionToken.read(conn) do
      {%{state: state, user: user}, conn} when state in @confirming ->
        with :ok <- SessionToken.check_csrf(conn),
             {:ok, kind} <- confirm(token, user, state) do
          json(conn, %{data: %{confirmed: kind}})
        end

      {_none, _conn} ->
        {:error, Auth.session_problem(:unauthenticated)}
    end
  end

  defp remind(%{confirmed_at: %DateTime{}}), do: :ok

  defp remind(user) do
    case Accounts.remind_account_confirmation(user) do
      {:ok, _email} -> :ok
      {:error, :rate_limited} -> {:error, Problem.new(:too_many_requests)}
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end

  # Every outcome is the same 202, so the result is dropped.
  defp send_by_email(email) do
    case Accounts.get_user_by_email(email) do
      nil -> :ok
      user -> Accounts.deliver_user_confirmation_instructions(user)
    end
  end

  # The tokens don't say what they are for, so each kind is tried in turn.
  defp confirm(token, user, state) do
    cond do
      confirms_account?(token, user) and
          match?({:ok, _user}, Accounts.confirm_user(token)) ->
        {:ok, "account"}

      state == :confirmation_required ->
        {:error, :not_found}

      match?({:ok, _user}, Accounts.update_user_email(user, token)) ->
        {:ok, "email"}

      match?({:ok, _credential}, Credentials.confirm_transfer(token, user)) ->
        {:ok, "credential_transfer"}

      true ->
        {:error, :not_found}
    end
  end

  defp confirms_account?(token, user) do
    case Accounts.get_user_by_confirmation_token(token) do
      %{id: id} -> id == user.id
      nil -> false
    end
  end

  defp read_email(body) do
    changeset =
      {%{}, %{email: :string}}
      |> cast(body, [:email])
      |> validate_required([:email])

    case Request.unknown_keys(body, [], [:email]) ++
           Errors.from_changeset(changeset) do
      [] -> {:ok, body["email"]}
      entries -> Errors.refuse(entries)
    end
  end
end
