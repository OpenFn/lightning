defmodule LightningWeb.API.CapabilitiesTest do
  # Single sign-on providers live in one cache the whole node shares, so a
  # test that sets one up can't run beside one that expects none.
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.SessionHelpers
  import LightningWeb.API.SpecHelpers
  import Lightning.Factories

  alias Lightning.AuthProviders
  alias Lightning.Config.API, as: ConfigAPI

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

        assert conn |> get(~p"/api/capabilities") |> json_response(200) ==
                 body(signup_enabled: allowed)
      end
    end

    test "says single sign-on is on once a provider is set up", %{conn: conn} do
      assert conn |> get(~p"/api/capabilities") |> json_response(200) ==
               body(single_sign_on_enabled: false)

      handler = create_handler()
      on_exit(fn -> AuthProviders.remove_handler(handler) end)

      assert conn |> get(~p"/api/capabilities") |> json_response(200) ==
               body(single_sign_on_enabled: true)

      AuthProviders.remove_handler(handler)

      assert conn |> get(~p"/api/capabilities") |> json_response(200) ==
               body(single_sign_on_enabled: false)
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

        assert conn |> get(~p"/api/capabilities") |> json_response(200) ==
                 body(first_setup_required: required),
               inspect({allowed, superuser?})
      end
    end
  end

  # The test config: signup and first setup off, no provider.
  defp body(attributes \\ []) do
    %{
      "data" => %{
        "type" => "capabilities",
        "id" => "lightning",
        "attributes" =>
          Map.merge(
            %{
              "version" => @version,
              "signup_enabled" => false,
              "single_sign_on_enabled" => false,
              "first_setup_required" => false
            },
            Map.new(attributes, fn {k, v} -> {to_string(k), v} end)
          ),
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
