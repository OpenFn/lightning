defmodule LightningWeb.API.AuthProviderTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.BypassHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.AuthProviders

  setup %{conn: conn} do
    bypass = Bypass.open()

    name =
      "sso-" <>
        (:crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower))

    on_exit(fn -> AuthProviders.remove_handler(name) end)

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json")
        |> with_pat(insert(:user, role: :superuser)),
      bypass: bypass,
      name: name,
      discovery_url: "http://localhost:#{bypass.port}/auth/.well-known"
    }
  end

  defp body(context, extra \\ %{}) do
    Map.merge(
      %{
        name: context.name,
        discovery_url: context.discovery_url,
        client_id: "lightning",
        client_secret: "s3cret"
      },
      extra
    )
  end

  defp redirect_uri(name),
    do: "#{LightningWeb.Endpoint.url()}/authenticate/#{name}/callback"

  describe "setting up the provider" do
    test "fetches the discovery document, saves and answers 201 without the secret",
         %{conn: conn, bypass: bypass} = context do
      expect_wellknown(bypass)

      data =
        conn
        |> put(~p"/api/auth_provider", Jason.encode!(body(context)))
        |> json_response(201)
        |> Map.fetch!("data")

      assert Map.drop(data, ["inserted_at", "updated_at"]) == %{
               "name" => context.name,
               "discovery_url" => context.discovery_url,
               "client_id" => "lightning",
               "redirect_uri" => redirect_uri(context.name)
             }

      assert AuthProviders.get_existing().client_secret == "s3cret"
    end

    test "replacing keeps the stored secret when none is sent, and answers 200",
         %{conn: conn, bypass: bypass} = context do
      expect_wellknown(bypass)

      AuthProviders.create(%{
        name: context.name,
        discovery_url: context.discovery_url,
        client_id: "old",
        client_secret: "kept",
        redirect_uri: redirect_uri(context.name)
      })

      conn
      |> put(
        ~p"/api/auth_provider",
        Jason.encode!(
          Map.delete(body(context, %{client_id: "new"}), :client_secret)
        )
      )
      |> json_response(200)

      assert %{client_id: "new", client_secret: "kept"} =
               AuthProviders.get_existing()
    end

    test "a discovery document that can't be fetched is 422 and nothing is saved",
         %{conn: conn, bypass: bypass} = context do
      Bypass.down(bypass)

      conn
      |> put(~p"/api/auth_provider", Jason.encode!(body(context)))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/discovery_url",
          "code" => "discovery_failed",
          "detail" => "could not connect to discovery endpoint"
        }
      ])

      refute AuthProviders.get_existing()
    end

    test "a missing field and an unknown key are reported together",
         %{conn: conn} = context do
      conn
      |> put(
        ~p"/api/auth_provider",
        Jason.encode!(
          body(context, %{allow_unverified_email: true})
          |> Map.delete(:client_id)
        )
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/allow_unverified_email",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/client_id",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "testing settings before saving" do
    test "answers 200 with the settings and saves nothing",
         %{conn: conn, bypass: bypass} = context do
      expect_wellknown(bypass)

      assert %{"data" => %{"name" => name}} =
               conn
               |> post(
                 ~p"/api/auth_provider/tests",
                 Jason.encode!(body(context))
               )
               |> json_response(200)

      assert name == context.name
      refute AuthProviders.get_existing()
    end
  end

  describe "reading and removing the provider" do
    test "reads it without the secret, removes it, then answers 404",
         %{conn: conn} = context do
      AuthProviders.create(%{
        name: context.name,
        discovery_url: context.discovery_url,
        client_id: "lightning",
        client_secret: "s3cret",
        redirect_uri: redirect_uri(context.name)
      })

      data = conn |> get(~p"/api/auth_provider") |> json_response(200)
      refute Map.has_key?(data["data"], "client_secret")

      assert conn |> delete(~p"/api/auth_provider") |> response(204) == ""
      refute AuthProviders.get_existing()

      conn |> get(~p"/api/auth_provider") |> assert_problem(404, :not_found, [])

      conn
      |> delete(~p"/api/auth_provider")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "anyone but a superuser gets 403 on every route", %{conn: conn} do
      {account, _key} = service_account_with_key()
      Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)

      for caller <- [
            with_pat(conn, insert(:user)),
            with_scopes(conn, account, ["users:write", "users:read"])
          ],
          {verb, path} <- [
            {:get, "/api/auth_provider"},
            {:put, "/api/auth_provider"},
            {:delete, "/api/auth_provider"},
            {:post, "/api/auth_provider/tests"}
          ] do
        caller
        |> dispatch(@endpoint, verb, path, "{}")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
