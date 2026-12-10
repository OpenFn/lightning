defmodule LightningWeb.API.PasswordResetController do
  @moduledoc """
  Resetting a forgotten password, for Lightning's own app. Neither route takes
  a token.

  `POST /api/password_resets` with `{"email": "…"}` emails a reset link to the
  account with that email, if there is one and it may sign in. It always
  answers 202 with no body, so it can't be used to find accounts. A body that
  isn't a JSON object is 400 `malformed`.

  `PUT /api/password_resets/:token` with `{"password": "…"}` (12 to 72
  characters) sets the new password, signs the person out everywhere and
  revokes every personal access token they hold, and doesn't sign them in. It
  answers 204 with no body. A used, expired or unknown token is 404
  `not_found`; a password that isn't valid, or any other key, is 422
  `invalid`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request

  action_fallback FallbackController

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body) do
      with email when is_binary(email) <- body["email"],
           %User{} = user <- Accounts.get_user_by_email(email),
           false <- Accounts.login_blocked?(user) do
        Accounts.deliver_user_reset_password_instructions(
          user,
          &url(~p"/users/reset_password/#{&1}")
        )
      end

      send_resp(conn, 202, "")
    end
  end

  def update(conn, %{"token" => token}) do
    body = conn.body_params
    attrs = Map.take(body, ["password"])

    with %User{} = user <- Accounts.get_user_by_reset_password_token(token),
         :ok <- Request.check_object(body),
         :ok <- refuse_unknown_keys(body, user, attrs),
         {:ok, _user} <- Accounts.reset_user_password(user, attrs) do
      send_resp(conn, 204, "")
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp refuse_unknown_keys(body, user, attrs) do
    case Request.unknown_keys(body, [], [:password]) do
      [] ->
        :ok

      unknown ->
        Errors.refuse(
          unknown ++
            Errors.from_changeset(User.password_changeset(user, attrs))
        )
    end
  end
end
