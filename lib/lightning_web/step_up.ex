defmodule LightningWeb.StepUp do
  @moduledoc """
  Which token a person called the API with, and whether their session token is
  stepped up: they entered their password or an MFA code in the last five
  minutes. The step-up is the session's sudo token
  (`Lightning.Accounts.generate_sudo_session_token/1`), the same one the
  LiveView sudo pages read, so a step-up in either counts in both.

  `LightningWeb.Plugs.PersonOrServiceAccountAuth` assigns `:session_token?`
  when the request was authenticated by the session token, so its session is
  already fetched.
  """
  import Plug.Conn

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Problem

  @doc "Whether the request was authenticated by the session token."
  @spec session?(Plug.Conn.t()) :: boolean()
  def session?(conn), do: conn.assigns[:session_token?] == true

  @doc "Whether the session token has been stepped up in the last five minutes."
  @spec stepped_up?(Plug.Conn.t()) :: boolean()
  def stepped_up?(
        %Plug.Conn{assigns: %{current_resource: %User{} = user}} = conn
      ) do
    with true <- session?(conn),
         encoded when is_binary(encoded) <- get_session(conn, :sudo_token),
         {:ok, token} <- Base.decode64(encoded) do
      Accounts.sudo_session_token_valid?(user, token)
    else
      _ -> false
    end
  end

  def stepped_up?(_conn), do: false

  @doc """
  `:ok` for a session token, `{:error, :forbidden}` for any other token: the
  route needs a person at the keyboard.
  """
  @spec require_session(Plug.Conn.t()) :: :ok | {:error, :forbidden}
  def require_session(conn),
    do: if(session?(conn), do: :ok, else: {:error, :forbidden})

  @doc """
  `:ok` for a stepped-up session token. Any other token is 403 `forbidden`,
  and a session token that isn't stepped up 403 `step_up_required`.
  """
  @spec require_step_up(Plug.Conn.t()) :: :ok | {:error, term()}
  def require_step_up(conn) do
    cond do
      not session?(conn) -> {:error, :forbidden}
      stepped_up?(conn) -> :ok
      true -> {:error, Problem.new(:step_up_required)}
    end
  end

  @doc "Steps the session up for five minutes. The session must be fetched."
  @spec put_step_up(Plug.Conn.t(), User.t()) :: Plug.Conn.t()
  def put_step_up(conn, %User{} = user) do
    token = Accounts.generate_sudo_session_token(user)
    put_session(conn, :sudo_token, Base.encode64(token))
  end
end
