defmodule LightningWeb.API.InstanceJSON do
  @moduledoc false

  def show(%{needs_setup: needs_setup} = assigns) do
    %{
      data: %{
        needs_setup: needs_setup,
        allow_signup: assigns.allow_signup,
        url: assigns.url,
        sign_in_providers:
          Enum.map(assigns.providers, &provider(&1, assigns.url))
      }
    }
  end

  # Every provider Lightning can sign in through today is an OIDC handler, so
  # each is `external`.
  defp provider(handler, url) do
    %{
      name: handler.name,
      kind: "external",
      start_url: url <> "/authenticate/" <> URI.encode(handler.name)
    }
  end
end
