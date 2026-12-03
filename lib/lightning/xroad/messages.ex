defmodule Lightning.XRoad.Messages do
  @moduledoc """
  What an X-Road call's outcome means, in plain words for the person who
  asked. X-Road's error types are matched without regard to case or
  underscores, since older Security Servers write them in camel case
  (`Server.ServerProxy.AccessDenied`).
  """

  @known %{
    "server.clientproxy.sslauthenticationfailed" =>
      "Your Security Server didn't accept OpenFn's connection. OpenFn's subsystem expects a TLS client certificate it trusts: check the subsystem's connection type and the certificate on both sides.",
    "server.serverproxy.accessdenied" =>
      "The provider's Security Server refused the call: OpenFn's subsystem isn't allowed to use this service.",
    "server.serverproxy.unknownhost" =>
      "The provider's Security Server couldn't find the host of the system behind this service. The provider needs to check the service's address.",
    "server.serverproxy.ioerror" =>
      "The provider's Security Server couldn't connect to the system behind this service, for example because a TLS handshake failed. The provider needs to check the service's address and certificate."
  }

  @doc "Describes why a call to the Security Server failed."
  @spec describe(Lightning.XRoad.Client.refusal()) :: String.t()
  def describe({:xroad, type, message, _status}) do
    Map.get_lazy(@known, normalize(type), fn ->
      case message do
        nil -> "X-Road refused the call (#{type})."
        message -> "X-Road refused the call (#{type}): #{message}"
      end
    end)
  end

  def describe({:http, status}),
    do: "The Security Server answered with HTTP #{status}."

  def describe(:timeout),
    do: "The Security Server didn't answer within 10 seconds."

  def describe({:transport, _reason}),
    do: "Lightning couldn't connect to your Security Server."

  def describe(:unreadable),
    do: "Lightning couldn't read the Security Server's answer."

  @doc "The service isn't among those OpenFn's subsystem is granted."
  @spec not_granted() :: String.t()
  def not_granted,
    do:
      "OpenFn's subsystem isn't granted this service. Its provider has to allow OpenFn's subsystem on their Security Server."

  @doc "The service is granted, but has no `GET` endpoint to call as it is."
  @spec granted_without_get() :: String.t()
  def granted_without_get,
    do:
      "OpenFn's subsystem is granted this service. It has no GET endpoint Lightning can call without parameters, so nothing was sent to it."

  @doc "X-Road delivered the call and the service answered below 500."
  @spec answered(pos_integer()) :: String.t()
  def answered(status),
    do:
      "X-Road delivered the call, and the service answered with HTTP #{status}."

  @doc "X-Road delivered the call and the service answered 500 or above."
  @spec failed(pos_integer()) :: String.t()
  def failed(status),
    do: "X-Road delivered the call, but the service failed with HTTP #{status}."

  defp normalize(type),
    do: type |> String.downcase() |> String.replace("_", "")
end
