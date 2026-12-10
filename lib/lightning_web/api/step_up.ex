defmodule LightningWeb.API.StepUp do
  @moduledoc """
  Whether a request is made with a session token, and whether that session is
  stepped up: the person entered their password or an MFA code in the last
  five minutes (`POST /api/session` again while signed in).

  A step-up is the session's sudo token, the same one the LiveView sudo pages
  set, so a step-up on either counts on both.

  `LightningWeb.Plugs.PersonOrServiceAccountAuth` marks a request it
  authenticated by session token with `assigns.session_token`.
  """
  import Plug.Conn

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Problem

  @validity_seconds 5 * 60

  @doc "Whether the request was authenticated by a session token."
  @spec session?(Plug.Conn.t()) :: boolean()
  def session?(conn), do: is_binary(conn.assigns[:session_token])

  @doc "Whether the request's session is stepped up."
  @spec stepped_up?(Plug.Conn.t()) :: boolean()
  def stepped_up?(conn) do
    with true <- session?(conn),
         %User{} = user <- conn.assigns[:current_resource],
         encoded when is_binary(encoded) <- get_session(conn, :sudo_token),
         {:ok, token} <- Base.decode64(encoded) do
      Accounts.sudo_session_token_valid?(user, token)
    else
      _ -> false
    end
  end

  @doc """
  When the step-up ends, or `nil` when the session isn't stepped up. The
  session must already be fetched.
  """
  @spec stepped_up_until(Plug.Conn.t(), User.t()) :: DateTime.t() | nil
  def stepped_up_until(conn, %User{} = user) do
    with encoded when is_binary(encoded) <- get_session(conn, :sudo_token),
         {:ok, token} <- Base.decode64(encoded),
         %{inserted_at: inserted_at} <-
           Accounts.get_sudo_session_token(user, token) do
      inserted_at
      |> DateTime.from_naive!("Etc/UTC")
      |> DateTime.add(@validity_seconds)
      |> DateTime.truncate(:second)
    else
      _ -> nil
    end
  end

  @doc """
  `:ok` on a stepped-up session. A request with any other token is 403
  `forbidden`, since only a person at the keyboard can step up, and a session
  that hasn't stepped up is 403 `step_up_required`.
  """
  @spec require(Plug.Conn.t()) :: :ok | {:error, :forbidden | Problem.t()}
  def require(conn) do
    cond do
      not session?(conn) -> {:error, :forbidden}
      stepped_up?(conn) -> :ok
      true -> {:error, Problem.new(:step_up_required)}
    end
  end

  @doc """
  `:ok` on a session token, any other token 403 `forbidden`.
  """
  @spec require_session(Plug.Conn.t()) :: :ok | {:error, :forbidden}
  def require_session(conn),
    do: if(session?(conn), do: :ok, else: {:error, :forbidden})

  @doc """
  Steps the session up for five minutes, replacing any step-up it had.
  """
  @spec step_up(Plug.Conn.t(), User.t()) :: Plug.Conn.t()
  def step_up(conn, %User{} = user) do
    with encoded when is_binary(encoded) <- get_session(conn, :sudo_token),
         {:ok, old} <- Base.decode64(encoded) do
      Accounts.delete_sudo_session_token(old)
    end

    token = Accounts.generate_sudo_session_token(user)
    put_session(conn, :sudo_token, Base.encode64(token))
  end
end
