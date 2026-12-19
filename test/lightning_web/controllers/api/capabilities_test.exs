defmodule LightningWeb.API.CapabilitiesTest do
  # Single sign-on providers live in one cache the whole node shares, so a
  # test that sets one up can't run beside one that expects none.
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.SessionHelpers
  import LightningWeb.API.SpecHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.AuthProviders
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Extensions.MockEdition

  @version to_string(Application.spec(:lightning, :vsn))

  setup do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("lightning-api-version", "2026-12-01")

    %{conn: conn}
  end

  describe "reading" do
    test "answers the same to anyone, with or without credentials, and nothing about them",
         %{conn: conn} do
      user = insert(:user, role: :superuser, first_name: "Ada")
      token = Lightning.Accounts.generate_api_token(user)

      for {caller, conn} <- [
            no_credentials: conn,
            personal_token:
              put_req_header(conn, "authorization", "Bearer #{token}"),
            session: session_conn(conn, user),
            garbage_token:
              put_req_header(conn, "authorization", "Bearer not-a-token")
          ] do
        answer = get(conn, ~p"/api/capabilities")

        assert assert_spec_response(answer, 200) == body(), inspect(caller)

        refute answer.resp_body =~ user.id, inspect(caller)
        refute answer.resp_body =~ user.email, inspect(caller)
        refute answer.resp_body =~ "Ada", inspect(caller)
      end
    end

    test "says whether people may sign up, as the config says now",
         %{conn: conn} do
      for allowed <- [true, false] do
        stub_flag(:allow_signup, allowed)

        assert read(conn) == body(auth_methods: [signup: allowed])
      end
    end

    test "says single sign-on is on once a provider is set up", %{conn: conn} do
      assert read(conn) == body(auth_methods: [single_sign_on: false])

      handler = create_handler()
      on_exit(fn -> AuthProviders.remove_handler(handler) end)

      assert read(conn) == body(auth_methods: [single_sign_on: true])

      AuthProviders.remove_handler(handler)

      assert read(conn) == body(auth_methods: [single_sign_on: false])
    end

    test "says a service account is on once one is set up, to its own token too",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      assert read(conn) == body(auth_methods: [service_account: true])
    end

    @tag create_initial_user: false
    test "says first setup is needed only while it is allowed and there is no superuser",
         %{conn: conn} do
      for {allowed, superuser?, required} <- [
            {true, false, true},
            {false, false, false},
            {true, true, false}
          ] do
        stub_flag(:allow_first_setup, allowed)
        if superuser?, do: insert(:user, role: :superuser)

        assert read(conn) == body(server: [first_setup_required: required]),
               inspect({allowed, superuser?})
      end
    end

    test "names the edition and features the edition extension gives, a feature it leaves out off",
         %{conn: conn} do
      for {edition, features, expected} <- [
            {:saas, %{billing: true, billing_accounts: true},
             [
               server: [edition: "saas"],
               features: [billing: true, billing_accounts: true]
             ]},
            {:saas, %{billing: true},
             [server: [edition: "saas"], features: [billing: true]]},
            {:open_source, %{}, []}
          ] do
        Mox.stub(MockEdition, :edition, fn -> edition end)
        Mox.stub(MockEdition, :features, fn -> features end)

        answer = get(conn, ~p"/api/capabilities")

        assert assert_spec_response(answer, 200) == body(expected),
               inspect({edition, features})
      end
    end
  end

  defp read(conn), do: conn |> get(~p"/api/capabilities") |> json_response(200)

  # The test config: no service account, no provider, signup and first setup
  # off, and the open-source edition. `changes` names keys to change under
  # each group of attributes.
  defp body(changes \\ []) do
    attributes =
      Enum.reduce(
        changes,
        %{
          "server" => %{
            "name" => "lightning",
            "version" => @version,
            "edition" => "open-source",
            "first_setup_required" => false
          },
          "auth_methods" => %{
            "cookie_session" => true,
            "personal_access_token" => true,
            "service_account" => false,
            "mfa" => true,
            "single_sign_on" => false,
            "signup" => false
          },
          "features" => %{"billing" => false, "billing_accounts" => false}
        },
        fn {group, keys}, attributes ->
          Map.update!(attributes, to_string(group), fn values ->
            Map.merge(values, Map.new(keys, fn {k, v} -> {to_string(k), v} end))
          end)
        end
      )

    %{
      "data" => %{
        "type" => "capabilities",
        "id" => "server",
        "attributes" => attributes,
        "links" => %{"self" => url(~p"/api/capabilities")}
      },
      "links" => %{"self" => url(~p"/api/capabilities")}
    }
  end

  defp stub_flag(flag, value) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn
      ^flag -> value
      other -> ConfigAPI.check_flag?(other)
    end)
  end

  defp create_handler do
    {:ok, handler} =
      AuthProviders.Handler.new("capabilities-test",
        wellknown: %AuthProviders.WellKnown{
          authorization_endpoint: "http://idp.test/authorization_endpoint",
          token_endpoint: "http://idp.test/token_endpoint",
          userinfo_endpoint: "http://idp.test/userinfo_endpoint"
        },
        client_id: "id",
        client_secret: "secret",
        redirect_uri: "http://localhost/callback_url"
      )

    {:ok, handler} = AuthProviders.create_handler(handler)
    handler
  end
end
