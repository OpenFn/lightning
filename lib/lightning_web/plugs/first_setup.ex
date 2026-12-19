defmodule LightningWeb.Plugs.FirstSetup do
  @moduledoc """
  Plug to redirect HTTP requests to `/first_setup` if there are no
  superusers in the system yet, unless first setup is disabled.
  """
  use LightningWeb, :controller
  alias Lightning.Accounts

  def init(opts), do: opts

  def call(conn, _opts) do
    case {required?(), conn.request_path} do
      {true, "/first_setup"} ->
        conn

      {true, _path} ->
        conn |> redirect(to: "/first_setup") |> halt()

      # Allowed and done, so the page sends people on.
      {false, "/first_setup"} ->
        if Lightning.Config.check_flag?(:allow_first_setup) == true,
          do: conn |> redirect(to: "/projects") |> halt(),
          else: conn

      {false, _path} ->
        conn
    end
  end

  @doc """
  Whether the instance is waiting for its first superuser: first setup is
  allowed and nobody has done it, so every page sends the browser to
  `/first_setup`.
  """
  @spec required?() :: boolean()
  def required? do
    Lightning.Config.check_flag?(:allow_first_setup) == true and
      not Accounts.has_one_superuser?()
  end
end
