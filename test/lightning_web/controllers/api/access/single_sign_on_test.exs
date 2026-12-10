defmodule LightningWeb.API.Access.SingleSignOnTest do
  @moduledoc """
  ACCESS-05: the identity providers `GET /api/instance` offers, and where their
  `start_url` leads. Signing in through the provider is a browser redirect
  flow (`LightningWeb.OidcControllerTest` covers matching by email, never
  creating an account, and refusing an account scheduled for deletion).

  Not async: the providers live in an instance-wide cache that async tests
  add handlers to.
  """
  use LightningWeb.ConnCase, async: false

  alias Lightning.AuthProviders

  defp providers,
    do:
      build_conn()
      |> get(~p"/api/instance")
      |> json_response(200)
      |> get_in(["data", "sign_in_providers"])

  test "instance.feature_off: no identity provider is offered without one set up" do
    assert providers() == []
  end

  test "offers the provider set up, whose start_url sends the browser to it" do
    wellknown = %AuthProviders.WellKnown{
      authorization_endpoint: "https://sso.example.org/authorize",
      token_endpoint: "https://sso.example.org/token",
      userinfo_endpoint: "https://sso.example.org/userinfo",
      jwks_uri: "https://sso.example.org/jwks",
      issuer: "https://sso.example.org"
    }

    {:ok, handler} =
      AuthProviders.Handler.new("keycloak",
        wellknown: wellknown,
        client_id: "id",
        client_secret: "secret",
        redirect_uri: "http://localhost/authenticate/keycloak/callback"
      )

    AuthProviders.create_handler(handler)
    on_exit(fn -> AuthProviders.remove_handler(handler) end)

    assert [%{"name" => "keycloak", "kind" => "external", "start_url" => url}] =
             providers()

    path = URI.parse(url).path
    assert path == "/authenticate/keycloak"

    conn = build_conn() |> get(path)
    assert redirected_to(conn) =~ "https://sso.example.org/authorize"
  end
end
