defmodule LightningWeb.API.PasswordResetController do
  @moduledoc """
  Resetting a forgotten password. Neither route takes a token.

  `POST /api/password_resets` with `{"email": "…"}` emails a reset link when
  an account has that email, and always answers 202 with no body, so it can't
  be used to find accounts.

  `PUT /api/password_resets/:token` with `{"password": "…"}` sets the password,
  ends every session the person has, revokes their personal access tokens, and
  hangs up their open connections. It doesn't sign them in. It answers 204,
  404 `not_found` for a token that is used, expired or unknown, and 422
  `invalid` for a password that breaks the rules.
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

    with :ok <- Request.check_object(body),
         {:ok, email} <- email(body) do
      case Accounts.get_user_by_email(email) do
        %User{} = user ->
          Accounts.deliver_user_reset_password_instructions(
            user,
            &url(~p"/users/reset_password/#{&1}")
          )

        nil ->
          :ok
      end

      send_resp(conn, 202, "")
    end
  end

  def update(conn, %{"token" => token}) do
    body = conn.body_params

    with {:ok, user} <- fetch_user(token),
         :ok <- Request.check_object(body),
         {:ok, password} <- password(body),
         {:ok, _user} <- reset(user, password) do
      send_resp(conn, 204, "")
    end
  end

  defp fetch_user(token) do
    case Accounts.get_user_by_reset_password_token(token) do
      %User{} = user -> {:ok, user}
      nil -> {:error, :not_found}
    end
  end

  defp reset(user, password) do
    case Accounts.reset_user_password(user, %{password: password}) do
      {:ok, user} -> {:ok, user}
      {:error, changeset} -> {:error, Errors.problem(changeset)}
    end
  end

  defp email(body), do: one_string(body, :email)
  defp password(body), do: one_string(body, :password)

  # The body holds just this one string; anything else is refused together.
  defp one_string(body, field) do
    changeset =
      {%{}, %{field => :string}}
      |> Ecto.Changeset.cast(body, [field])
      |> Ecto.Changeset.validate_required(field)

    case Request.unknown_keys(body, [], [field]) ++
           Errors.from_changeset(changeset) do
      [] -> {:ok, Ecto.Changeset.get_field(changeset, field)}
      entries -> Errors.refuse(entries)
    end
  end
end
