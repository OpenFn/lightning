defmodule LightningWeb.API.AccountController do
  @moduledoc """
  A person's own account under `/api/me`: reading it, their personal access
  tokens, MFA and their GitHub connection.

  Only a person has an account, so the service account and a repo connection
  get 403 `forbidden` on every route here
  (`Lightning.Policies.Users`, `:read_own_account`).

  Some routes need a person at the keyboard, so take only a session token
  (`LightningWeb.API.StepUp`); a personal access token gets 403 `forbidden`.
  A few also need the session stepped up, and answer 403 `step_up_required`
  without it:

  - `GET /api/me`, `GET /api/me/tokens`, `DELETE /api/me/tokens/:id`: either
    token.
  - `POST /api/me/tokens`: session, stepped up.
  - `GET /api/me/mfa`: session; `backup_codes` is `null` unless stepped up.
  - `POST /api/me/mfa`, `PUT /api/me/mfa`: session.
  - `DELETE /api/me/mfa`, `POST /api/me/mfa/backup_codes`: session, stepped up.
  - `DELETE /api/me/github_connection`: session.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserTOTP
  alias Lightning.VersionControl
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.StepUp
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:users, :read_own_account}

  def show(conn, _params) do
    user = conn.assigns.scope.actor

    render(conn, :show,
      user: user,
      session?: StepUp.session?(conn),
      conn: conn
    )
  end

  ## Personal access tokens

  def tokens(conn, _params) do
    tokens = Accounts.list_api_tokens(conn.assigns.scope.actor)
    render(conn, :tokens, tokens: tokens)
  end

  def create_token(conn, _params) do
    with :ok <- StepUp.require(conn),
         :ok <- Request.check_object(conn.body_params),
         :ok <- Errors.refuse(Request.unknown_keys(conn.body_params, [], [])),
         {:ok, token} <- Accounts.create_api_token(conn.assigns.scope.actor) do
      conn |> put_status(201) |> render(:token, token: token, whole: true)
    end
  end

  def delete_token(conn, _params) do
    user = conn.assigns.scope.actor

    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, token} <- own_token(user, id),
         {:ok, _} <- Accounts.delete_token(token) do
      send_resp(conn, 204, "")
    end
  end

  defp own_token(user, id) do
    case Accounts.get_own_api_token(user, id) do
      nil -> {:error, :not_found}
      token -> {:ok, token}
    end
  end

  ## MFA

  def mfa(conn, _params) do
    with :ok <- StepUp.require_session(conn) do
      render_mfa(conn, 200, conn.assigns.scope.actor)
    end
  end

  def start_mfa(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn),
         :ok <- Request.check_object(conn.body_params),
         :ok <- Errors.refuse(Request.unknown_keys(conn.body_params, [], [])) do
      secret = NimbleTOTP.secret()

      conn
      |> put_status(201)
      |> render(:mfa_setup,
        secret: encode_secret(secret),
        otpauth_uri:
          NimbleTOTP.otpauth_uri("OpenFn:#{user.email}", secret,
            issuer: "OpenFn"
          )
      )
    end
  end

  def enable_mfa(conn, _params) do
    user = conn.assigns.scope.actor
    body = conn.body_params

    with :ok <- StepUp.require_session(conn),
         :ok <- Request.check_object(body),
         {:ok, secret, code} <- read_mfa_body(body),
         totp = Accounts.get_user_totp(user) || %UserTOTP{user_id: user.id},
         {:ok, _totp} <-
           Accounts.upsert_user_totp(%{totp | secret: secret}, %{code: code}) do
      user = Accounts.get_user!(user.id)

      conn =
        if user.mfa_enabled and not conn.assigns.scope.actor.mfa_enabled,
          do: StepUp.step_up(conn, user),
          else: conn

      render_mfa(conn, 200, user, true)
    end
  end

  def disable_mfa(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require(conn) do
      case Accounts.get_user_totp(user) do
        nil ->
          send_resp(conn, 204, "")

        totp ->
          with {:ok, _} <- Accounts.delete_user_totp(totp),
               do: send_resp(conn, 204, "")
      end
    end
  end

  def regenerate_backup_codes(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require(conn),
         :ok <- mfa_on(user),
         {:ok, _user} <- Accounts.regenerate_user_backup_codes(user) do
      render_mfa(conn, 201, user, true)
    end
  end

  ## GitHub

  def disconnect_github(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn) do
      if user.github_oauth_token,
        do: VersionControl.delete_github_oauth_grant(user)

      send_resp(conn, 204, "")
    end
  end

  defp mfa_on(%User{mfa_enabled: true}), do: :ok

  # Without MFA there are no backup codes to replace.
  defp mfa_on(_user), do: {:error, :not_found}

  defp render_mfa(conn, status, user, codes? \\ nil) do
    codes? = if is_nil(codes?), do: StepUp.stepped_up?(conn), else: codes?

    codes =
      if codes? and user.mfa_enabled,
        do: Accounts.list_user_backup_codes(user),
        else: nil

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> render(:mfa, enabled: user.mfa_enabled, backup_codes: codes)
  end

  defp read_mfa_body(body) do
    entries =
      Request.unknown_keys(body, [], [:secret, :code]) ++
        secret_entries(body["secret"]) ++ code_entries(body["code"])

    case entries do
      [] ->
        {:ok, secret} = decode_secret(body["secret"])
        {:ok, secret, body["code"]}

      entries ->
        Errors.refuse(entries)
    end
  end

  defp secret_entries(nil),
    do: [Errors.entry(["secret"], {"can't be blank", code: :required})]

  defp secret_entries(secret) when is_binary(secret) do
    case decode_secret(secret) do
      {:ok, _secret} ->
        []

      :error ->
        [
          Errors.entry(
            ["secret"],
            {"is not a secret from POST /api/me/mfa", code: :format}
          )
        ]
    end
  end

  defp secret_entries(_other),
    do: [Errors.entry(["secret"], {"is invalid", code: :type})]

  defp code_entries(nil),
    do: [Errors.entry(["code"], {"can't be blank", code: :required})]

  defp code_entries(code) when is_binary(code), do: []

  defp code_entries(_other),
    do: [Errors.entry(["code"], {"is invalid", code: :type})]

  defp encode_secret(secret), do: Base.encode32(secret, padding: false)

  defp decode_secret(text) do
    case Base.decode32(String.upcase(text), padding: false) do
      {:ok, secret} when byte_size(secret) >= 10 -> {:ok, secret}
      _ -> :error
    end
  end
end
