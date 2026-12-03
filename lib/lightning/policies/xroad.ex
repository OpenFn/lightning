defmodule Lightning.Policies.XRoad do
  @moduledoc """
  Who may use the instance's X-Road setting. Anyone signed in may read it,
  read the directory and test a connection; only a superuser or the service
  account may change it. Every action needs the `organizations:write` grant,
  since the setting is OpenFn's identity as an organization on X-Road. A
  repo connection holds no such grant and is refused.

  The rules read only the caller, so `LightningWeb.Plugs.AuthorizeAction`
  settles them before anything is loaded.
  """
  @behaviour Bodyguard.Policy

  alias Lightning.Policies.Decision
  alias Lightning.Scope

  @type actions :: :read_xroad | :test_xroad | :write_xroad

  @grant "organizations:write"

  @spec authorize(actions(), Scope.t(), any()) :: Decision.answer()
  def authorize(action, %Scope{} = scope, subject)
      when action in [:read_xroad, :test_xroad],
      do: Decision.instance(scope, subject, @grant, true)

  def authorize(:write_xroad, %Scope{} = scope, subject),
    do: Decision.instance(scope, subject, @grant, Scope.instance_wide?(scope))
end
