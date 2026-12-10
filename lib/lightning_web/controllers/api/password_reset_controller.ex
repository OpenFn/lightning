defmodule LightningWeb.API.PasswordResetController do
  @moduledoc """
  Resetting a forgotten password. Neither route takes a token: the emailed
  link is the proof.

  `POST /api/password_resets` takes `{"email": "…"}`. If an account has that
  email, Lightning emails it a link to the app's reset page. It always answers
  202 with no body, so it can't be used to find accounts. A body that isn't a
  JSON object is 400 `malformed`, and an `email` that is missing or not a
  string, or any other key, is 422 `invalid`.

  `PUT /api/password_resets/:token` takes `{"password": "…"}`, 12 to 72
  characters. `:token` is from the emailed link, which works once, for a day.
  It signs the person out everywhere, revokes every personal access token they
  hold, hangs up their open connections, and doesn't sign them in. It answers
  204 with no body. A used, expired or unknown token is 404 `not_found`,
  before the body is read.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request

  action_fallback FallbackController

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body),
         {:ok, email} <- read_field(body, :email) do
      case Accounts.get_user_by_email(email) do
        nil ->
          :ok

        user ->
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

    with {:ok, user} <- fetch_user(token),
         :ok <- Request.check_object(body),
         {:ok, password} <- read_field(body, :password),
         {:ok, _user} <- reset(user, password) do
      send_resp(conn, 204, "")
    end
  end

  defp fetch_user(token) do
    case Accounts.get_user_by_reset_password_token(token) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  # The password's own rules (length) come from the account's changeset, so
  # a bad one is reported at `#/password` like any other body error.
  defp reset(user, password) do
    case Accounts.reset_user_password(user, %{password: password}) do
      {:ok, user} -> {:ok, user}
      {:error, changeset} -> {:error, Errors.problem(changeset)}
    end
  end

  defp read_field(body, field) do
    key = Atom.to_string(field)

    changeset =
      {%{}, %{field => :string}}
      |> cast(body, [field])
      |> validate_required([field])

    case Request.unknown_keys(body, [], [field]) ++
           Errors.from_changeset(changeset) do
      [] -> {:ok, Map.fetch!(body, key)}
      entries -> Errors.refuse(entries)
    end
  end
end
