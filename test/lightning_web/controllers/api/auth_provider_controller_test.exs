defmodule LightningWeb.API.AuthProviderControllerTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.BypassHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts
  alias Lightning.AuthProviders
  alias Lightning.AuthProviders.AuthConfig

  setup %{conn: conn} do
    bypass = Bypass.open()

    name =
      "sso" <> (:crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower))

    on_exit(fn -> AuthProviders.remove_handler(name) end)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> assign_bearer(
         Accounts.generate_api_token(insert(:user, role: :superuser))
       ),
     bypass: bypass,
     name: name,
     discovery_url: "http://localhost:#{bypass.port}/auth/.well-known"}
  end

  defp body(ctx, extra \\ %{}) do
    Map.merge(
      %{
        "name" => ctx.name,
        "discovery_url" => ctx.discovery_url,
        "client_id" => "lightning",
        "client_secret" => "shh"
      },
      extra
    )
  end

  defp redirect_uri(name),
    do: "#{LightningWeb.Endpoint.url()}/authenticate/#{name}/callback"

  describe "PUT /api/auth_provider" do
    test "sets one up after fetching its discovery document, answering 201 without the secret",
         %{conn: conn, bypass: bypass} = ctx do
      expect_wellknown(bypass)

      response =
        conn |> put(~p"/api/auth_provider", body(ctx)) |> json_response(201)

      assert %{
               "data" => %{
                 "name" => name,
                 "discovery_url" => url,
                 "client_id" => "lightning",
                 "redirect_uri" => redirect,
                 "inserted_at" => _,
                 "updated_at" => _
               }
             } = response

      refute Map.has_key?(response["data"], "client_secret")

      assert {name, url, redirect} ==
               {ctx.name, ctx.discovery_url, redirect_uri(ctx.name)}

      assert %AuthConfig{client_secret: "shh"} = AuthProviders.get_existing()
    end

    test "replaces one with 200, keeping the stored secret when none is sent",
         %{conn: conn, bypass: bypass} = ctx do
      expect_wellknown(bypass)
      {:ok, _} = AuthProviders.create(Map.put(body(ctx), "redirect_uri", "x"))

      conn
      |> put(
        ~p"/api/auth_provider",
        Map.delete(body(ctx, %{"client_id" => "new-id"}), "client_secret")
      )
      |> json_response(200)

      assert %AuthConfig{client_id: "new-id", client_secret: "shh"} =
               AuthProviders.get_existing()
    end

    test "a discovery document that can't be fetched, or names no endpoints, is 422 discovery_failed and saves nothing",
         %{conn: conn, bypass: bypass} = ctx do
      Bypass.expect(bypass, "GET", "auth/.well-known", fn conn ->
        Plug.Conn.resp(conn, 200, Jason.encode!(%{"issuer" => "x"}))
      end)

      conn
      |> put(~p"/api/auth_provider", body(ctx))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/discovery_url",
          "code" => "discovery_failed",
          "detail" => "has no authorization or token endpoint"
        }
      ])

      refute AuthProviders.get_existing()
    end

    test "refuses unknown keys and a bad name together, before fetching anything",
         %{conn: conn} = ctx do
      conn
      |> put(
        ~p"/api/auth_provider",
        body(ctx, %{"name" => "Bad Name", "extra" => 1})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/extra",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/name",
          "code" => "format",
          "detail" =>
            "must be lower-case and only contain alphanumeric, dash and underscore characters"
        }
      ])
    end
  end

  describe "POST /api/auth_provider/connection_tests" do
    test "tests unsaved settings and saves nothing",
         %{conn: conn, bypass: bypass} = ctx do
      expect_wellknown(bypass)

      assert %{
               "data" => %{
                 "discovery_url" => url,
                 "redirect_uri" => redirect,
                 "authorization_endpoint" => authz,
                 "token_endpoint" => token
               }
             } =
               conn
               |> post(~p"/api/auth_provider/connection_tests", body(ctx))
               |> json_response(200)

      assert url == ctx.discovery_url
      assert redirect == redirect_uri(ctx.name)
      assert authz == "http://localhost:#{bypass.port}/authorization_endpoint"
      assert token == "http://localhost:#{bypass.port}/token_endpoint"
      refute AuthProviders.get_existing()
    end

    test "a failing configuration is 422 discovery_failed",
         %{conn: conn, bypass: bypass} = ctx do
      Bypass.down(bypass)

      conn
      |> post(~p"/api/auth_provider/connection_tests", body(ctx))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/discovery_url",
          "code" => "discovery_failed",
          "detail" => "could not connect to discovery endpoint"
        }
      ])
    end
  end

  describe "GET and DELETE /api/auth_provider" do
    test "reads the provider without its secret, and 404 when there is none",
         %{conn: conn} = ctx do
      assert_problem(get(conn, ~p"/api/auth_provider"), 404, :not_found, [])

      {:ok, _} =
        AuthProviders.create(
          Map.put(body(ctx), "redirect_uri", redirect_uri(ctx.name))
        )

      data =
        conn
        |> get(~p"/api/auth_provider")
        |> json_response(200)
        |> Map.fetch!("data")

      assert data["name"] == ctx.name
      refute Map.has_key?(data, "client_secret")
    end

    test "turns single sign-on off at once, and 404 when there is none",
         %{conn: conn} = ctx do
      {:ok, _} = AuthProviders.create(Map.put(body(ctx), "redirect_uri", "x"))

      assert response(delete(conn, ~p"/api/auth_provider"), 204) == ""
      refute AuthProviders.get_existing()
      assert_problem(delete(conn, ~p"/api/auth_provider"), 404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "a person who isn't a superuser and the service account are refused on every route",
         %{conn: conn} = ctx do
      person = Accounts.generate_api_token(insert(:user))

      {service_account, _} =
        with_service_account(
          build_conn() |> put_req_header("accept", "application/json"),
          [
            "users:write",
            "projects:write"
          ]
        )

      for caller <- [assign_bearer(conn, person), service_account],
          request <- [
            &get(&1, ~p"/api/auth_provider"),
            &put(&1, ~p"/api/auth_provider", body(ctx)),
            &delete(&1, ~p"/api/auth_provider"),
            &post(&1, ~p"/api/auth_provider/connection_tests", body(ctx))
          ] do
        caller |> request.() |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
