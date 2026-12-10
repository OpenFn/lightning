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

  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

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

  test "reading the instance answers its whole description, with the admin email only to a signed-in session" do
    data =
      build_conn()
      |> get(~p"/api/instance")
      |> json_response(200)
      |> Map.fetch!("data")

    assert Map.keys(data) |> Enum.sort() ==
             ~w(admin_email ai_assistant allow_signup github_connect_url github_sync
                needs_setup purge_deleted_after_days release sign_in_providers url)

    assert data["admin_email"] == nil
    assert data["url"] == LightningWeb.Endpoint.url()

    assert Map.keys(data["release"]) |> Enum.sort() ==
             ~w(branch commit image_tag label)

    signed_in =
      build_conn()
      |> session_conn(insert(:user))
      |> get(~p"/api/instance")
      |> json_response(200)

    assert signed_in["data"]["admin_email"] ==
             Lightning.Config.instance_admin_email()
  end
end
