defmodule LightningWeb.API.MfaController do
  @moduledoc """
  The signed-in person's own multi-factor authentication, on `/api/v3/me/mfa`.
  Every action takes only a session token (`LightningWeb.API.StepUp`); any
  other token is 403 `forbidden`, the service account's included.

    * `GET` reads the settings. `backup_codes` is `null` unless the session has
      stepped up.
    * `POST` starts setting up: a new secret and its `otpauth://` URI, to show
      as a QR code. Nothing is saved.
    * `PUT` turns MFA on with that secret and a code from the authenticator.
      The first time, it issues ten backup codes and steps the session up so
      the app can show them. A code that doesn't match is 422 `invalid` with a
      `mismatch` entry at the code.
    * `DELETE` turns MFA off, on a session that has stepped up.
    * `POST /api/v3/me/mfa/backup_codes` replaces every backup code, on a
      session that has stepped up; the old codes stop working at once. Without
      MFA on it is 403 `forbidden`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.UserTOTP
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.StepUp
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MeJSON
  plug AuthorizeAction, {:users, :manage_own_account}

  def show(conn, _params) do
    with :ok <- StepUp.require_session(conn) do
      render_settings(conn, 200, conn.assigns.scope.actor)
    end
  end

  def create(conn, _params) do
    with :ok <- StepUp.require_session(conn) do
      user = conn.assigns.scope.actor
      secret = NimbleTOTP.secret()

      uri =
        NimbleTOTP.otpauth_uri("OpenFn:#{user.email}", secret, issuer: "OpenFn")

      conn
      |> put_status(201)
      |> put_resp_header("cache-control", "no-store")
      |> render("mfa_setup.json",
        secret: Base.encode32(secret, padding: false),
        otpauth_uri: uri
      )
    end
  end

  def update(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn),
         {:ok, body} <-
           Request.document(conn, "mfa-settings", attributes: [:secret, :code]),
         {:ok, secret, code} <- read_setup(body),
         {:ok, _totp} <- turn_on(user, secret, code, body) do
      user = Accounts.get_user!(user.id)

      conn =
        if conn.assigns.scope.actor.mfa_enabled,
          do: conn,
          else: StepUp.step_up(conn, user)

      render_settings(conn, 200, user)
    end
  end

  def delete(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_step_up(conn) do
      case Accounts.get_user_totp(user) do
        nil ->
          send_resp(conn, 204, "")

        totp ->
          with {:ok, _deleted} <- Accounts.delete_user_totp(totp),
               do: send_resp(conn, 204, "")
      end
    end
  end

  def regenerate_backup_codes(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_step_up(conn),
         :ok <- if(user.mfa_enabled, do: :ok, else: {:error, :forbidden}),
         {:ok, user} <- Accounts.regenerate_user_backup_codes(user) do
      render_settings(conn, 201, user)
    end
  end

  defp render_settings(conn, status, user) do
    codes =
      if StepUp.stepped_up?(conn, user),
        do: Accounts.list_user_backup_codes(user)

    conn
    |> put_status(status)
    |> put_resp_header("cache-control", "no-store")
    |> render("mfa.json", user: user, backup_codes: codes, conn: conn)
  end

  defp read_setup(body) do
    under = [:data, :attributes]
    secret = body.attributes["secret"]
    code = body.attributes["code"]

    entries =
      body.entries ++
        required_string(secret, under ++ [:secret]) ++
        required_string(code, under ++ [:code]) ++
        secret_format(secret, under ++ [:secret])

    with :ok <- Errors.refuse(entries) do
      {:ok, Base.decode32!(secret, padding: false), code}
    end
  end

  defp required_string(value, _path) when is_binary(value) and value != "",
    do: []

  defp required_string(nil, path),
    do: [Errors.entry(path, {"can't be blank", code: :required})]

  defp required_string(_value, path),
    do: [Errors.entry(path, {"is invalid", code: :type})]

  defp secret_format(secret, path) when is_binary(secret) and secret != "" do
    case Base.decode32(secret, padding: false) do
      {:ok, _raw} -> []
      :error -> [Errors.entry(path, {"is not a valid secret", code: :format})]
    end
  end

  defp secret_format(_secret, _path), do: []

  defp turn_on(user, secret, code, body) do
    totp = Accounts.get_user_totp(user) || %UserTOTP{user_id: user.id}

    case Accounts.upsert_user_totp(%{totp | secret: secret}, %{code: code}) do
      {:ok, totp} ->
        {:ok, totp}

      {:error, _changeset} ->
        Errors.refuse([
          Errors.entry(
            body.attributes_under ++ [:code],
            {"does not match the secret", code: :mismatch}
          )
        ])
    end
  end
end
