defmodule LightningWeb.API.StepUp do
  @moduledoc """
  What kind of person token a request carries, and whether its session has
  stepped up.

  A few account routes take only a session token (`LightningWeb.SessionToken`),
  because they need a person at the keyboard, and a few of those also need
  the session to have stepped up: the person entered their password or an MFA
  code in the last five minutes, through `POST /api/session`. A step-up is the
  sudo token the LiveView sudo pages already use, kept in the session as
  `:sudo_token`, so a step-up on either side counts on both.

  `LightningWeb.Plugs.PersonOrServiceAccountAuth` marks a request that
  authenticated with a session token. Any other caller is refused by
  `require_session/1` with 403 `forbidden`, as for a route not open to its
  token kind, and a session that hasn't stepped up by `require_step_up/1` with
  403 `step_up_required`.
  """
  import Plug.Conn

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Problem

  @doc "Whether the request authenticated with a session token."
  @spec session?(Plug.Conn.t()) :: boolean()
  def session?(conn), do: conn.private[:lightning_session_token] == true

  @doc "`:ok` for a session token, `{:error, :forbidden}` for any other."
  @spec require_session(Plug.Conn.t()) :: :ok | {:error, :forbidden}
  def require_session(conn),
    do: if(session?(conn), do: :ok, else: {:error, :forbidden})

  @doc """
  `:ok` for a session token that has stepped up. A session that hasn't is
  403 `step_up_required`, and any other token 403 `forbidden`.
  """
  @spec require_step_up(Plug.Conn.t()) :: :ok | {:error, term()}
  def require_step_up(conn) do
    with :ok <- require_session(conn) do
      if stepped_up?(conn, conn.assigns.current_resource),
        do: :ok,
        else: {:error, Problem.new(:step_up_required)}
    end
  end

  @doc """
  Whether the session holds a sudo token for `user` that is still valid. The
  session must already be fetched.
  """
  @spec stepped_up?(Plug.Conn.t(), User.t()) :: boolean()
  def stepped_up?(conn, %User{} = user) do
    with true <- Map.has_key?(conn.private, :plug_session),
         encoded when is_binary(encoded) <- get_session(conn, :sudo_token),
         {:ok, token} <- Base.decode64(encoded) do
      Accounts.sudo_session_token_valid?(user, token)
    else
      _ -> false
    end
  end

  @doc """
  Steps the session up for five minutes, replacing any earlier step-up. The
  session must already be fetched.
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
