defmodule LightningWeb.Plugs.RequireSessionToken do
  @moduledoc """
  Admits only a request `LightningWeb.Plugs.PersonOrServiceAccountAuth`
  authenticated by Lightning's own session token. Any other token it accepted,
  a personal access token, a repo connection or the service account, is a
  token kind the route isn't open to, and is refused with 403 `forbidden`.

  The AI assistant takes only a session token, because a person must have
  accepted its disclaimer in Lightning's app before anything is sent to it.
  """
  alias LightningWeb.API.Problem

  def init(opts), do: opts

  def call(%Plug.Conn{assigns: %{session_token?: true}} = conn, _opts), do: conn

  def call(conn, _opts), do: Problem.halt(conn, Problem.new(:forbidden))
end
