defmodule LightningWeb.API.Access.InstanceTest do
  # Sign-in providers live in a store every test shares, so a test that lists
  # them can't run beside one that adds a provider.
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories

  alias Lightning.AuthProviders
  alias Lightning.Config.API, as: ConfigAPI

  defp stub_flags(flags) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Keyword.get_lazy(flags, flag, fn -> ConfigAPI.check_flag?(flag) end)
    end)
  end

  defp add_provider(name) do
    {:ok, handler} =
      AuthProviders.Handler.new(name,
        wellknown: %AuthProviders.WellKnown{
          authorization_endpoint: "http://idp.example/authorize",
          token_endpoint: "http://idp.example/token",
          userinfo_endpoint: "http://idp.example/userinfo",
          jwks_uri: "http://idp.example/jwks",
          issuer: "http://idp.example"
        },
        client_id: "id",
        client_secret: "secret",
        redirect_uri: "http://localhost/callback_url"
      )

    AuthProviders.create_handler(handler)
    on_exit(fn -> AuthProviders.remove_handler(handler) end)
  end

  defp read_instance,
    do:
      build_conn()
      |> put_req_header("accept", "application/json")
      |> get(~p"/api/instance")

  describe "reading the instance" do
    @tag create_initial_user: false
    test "a new instance needs setup, and offers sign-up and its provider, without a token" do
      stub_flags(allow_first_setup: true, allow_signup: true)
      add_provider("keycloak")
      url = LightningWeb.Endpoint.url()

      assert json_response(read_instance(), 200) == %{
               "data" => %{
                 "needs_setup" => true,
                 "allow_signup" => true,
                 "url" => url,
                 "sign_in_providers" => [
                   %{
                     "name" => "keycloak",
                     "kind" => "external",
                     "start_url" => url <> "/authenticate/keycloak"
                   }
                 ]
               }
             }
    end

    test "no longer needs setup once a superuser exists" do
      stub_flags(allow_first_setup: true)
      insert(:user, role: :superuser)

      assert %{"needs_setup" => false} =
               json_response(read_instance(), 200)["data"]
    end

    test "never needs setup when first setup is off, as with a service account" do
      stub_flags(allow_first_setup: false)

      assert %{"needs_setup" => false} =
               json_response(read_instance(), 200)["data"]
    end

    test "offers no sign-up and no provider on an instance with both off" do
      stub_flags(allow_first_setup: false, allow_signup: false)

      assert %{"allow_signup" => false, "sign_in_providers" => []} =
               json_response(read_instance(), 200)["data"]
    end
  end
end
