defmodule LightningWeb.API.Admin.AuthProviderTest do
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.BypassHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.AuthProviders

  setup %{conn: conn} do
    bypass = Bypass.open()

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> with_pat(insert(:user, role: :superuser)),
      bypass: bypass,
      discovery_url: "#{endpoint_url(bypass)}/auth/.well-known"
    }
  end

  defp body(url, extra \\ %{}) do
    Map.merge(
      %{
        name: "keycloak",
        discovery_url: url,
        client_id: "lightning",
        client_secret: "s3cret"
      },
      extra
    )
  end

  describe "ADMIN-10 setting up the sign-in provider" do
    test "a superuser sets one up (201), reads it without its secret, replaces it (200) and removes it",
         %{conn: conn, bypass: bypass, discovery_url: url} do
      expect_wellknown(bypass)

      assert_problem(get(conn, ~p"/api/auth_provider"), 404, :not_found, [])

      created = put(conn, ~p"/api/auth_provider", body(url))
      assert %{"data" => data} = json_response(created, 201)

      assert %{
               "name" => "keycloak",
               "discovery_url" => ^url,
               "client_id" => "lightning",
               "redirect_uri" => redirect_uri
             } = data

      assert redirect_uri ==
               "#{LightningWeb.Endpoint.url()}/authenticate/keycloak/callback"

      refute Map.has_key?(data, "client_secret")

      shown = conn |> get(~p"/api/auth_provider") |> json_response(200)
      assert shown["data"]["name"] == "keycloak"
      refute Map.has_key?(shown["data"], "client_secret")

      replaced =
        put(conn, ~p"/api/auth_provider", %{
          name: "keycloak",
          discovery_url: url,
          client_id: "other"
        })

      assert %{"data" => %{"client_id" => "other"}} =
               json_response(replaced, 200)

      assert AuthProviders.get_existing().client_secret == "s3cret"

      assert conn |> delete(~p"/api/auth_provider") |> response(204) == ""
      assert AuthProviders.get_existing() == nil
      assert_problem(delete(conn, ~p"/api/auth_provider"), 404, :not_found, [])
    end

    test "a configuration is tested before it is saved, and the test saves nothing",
         %{conn: conn, bypass: bypass, discovery_url: url} do
      expect_wellknown(bypass)

      tested = post(conn, ~p"/api/auth_provider/tests", body(url))

      assert %{
               "data" => %{
                 "name" => "keycloak",
                 "client_id" => "lightning",
                 "inserted_at" => nil
               }
             } = json_response(tested, 200)

      assert AuthProviders.get_existing() == nil
    end

    test "a discovery document without the endpoints is refused, by the test and the save",
         %{conn: conn, bypass: bypass, discovery_url: url} do
      expect_wellknown(bypass, %{"issuer" => "x"})

      for path <- [~p"/api/auth_provider/tests", ~p"/api/auth_provider"] do
        conn =
          if path =~ "tests",
            do: post(conn, path, body(url)),
            else: put(conn, path, body(url))

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/discovery_url",
            "code" => "discovery_failed",
            "detail" => "names no authorization or token endpoint"
          }
        ])
      end

      assert AuthProviders.get_existing() == nil
    end

    test "a discovery URL that can't be reached is refused", %{
      conn: conn,
      bypass: bypass,
      discovery_url: url
    } do
      Bypass.down(bypass)
      conn = put(conn, ~p"/api/auth_provider", body(url))
      body = assert_problem(conn, 422, :invalid)

      assert [%{"pointer" => "#/discovery_url", "code" => "discovery_failed"}] =
               body["errors"]
    end

    test "missing fields, a bad name and unknown keys answer together", %{
      conn: conn
    } do
      conn =
        put(conn, ~p"/api/auth_provider", %{name: "Bad Name", colour: "red"})

      body = assert_problem(conn, 422, :invalid)

      codes =
        body["errors"] |> Enum.map(&{&1["pointer"], &1["code"]}) |> Enum.sort()

      assert {"#/colour", "unknown_key"} in codes
      assert {"#/client_id", "required"} in codes
      assert {"#/name", "format"} in codes
    end

    test "anyone but a superuser is refused, the service account included" do
      base = put_req_header(build_conn(), "accept", "application/json")

      assert_problem(
        base |> with_pat(insert(:user)) |> get(~p"/api/auth_provider"),
        403,
        :forbidden,
        []
      )

      {sa, _account} =
        with_service_account(base, ["users:write", "projects:write"])

      assert_problem(get(sa, ~p"/api/auth_provider"), 403, :forbidden, [])
    end
  end
end
