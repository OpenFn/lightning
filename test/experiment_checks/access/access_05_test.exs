defmodule LightningWeb.ExperimentChecks.Access.Access05Test do
  @moduledoc """
  ACCESS-05: User can log in through an external identity provider (SSO).

  Spec: `GET /api/instance` (`sign_in_providers` and their `start_url`) and
  `GET /api/session`, account.md. The provider is a Bypass server that answers
  OpenID Connect discovery, token and JWKS requests. The test plays the
  browser: it follows `start_url` to the provider, then returns to the
  `redirect_uri` Lightning gave the provider, as the provider would.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.BypassHelpers, only: [sign_id_token: 1, jwks: 0]
  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]

  alias Lightning.Accounts.User
  alias Lightning.AuthProviders.AuthConfig
  alias Lightning.Repo

  @client_id "lightning"

  defp provider(_context) do
    bypass = Bypass.open()
    base = "http://localhost:#{bypass.port}"
    name = "sso" <> String.downcase(Base.encode16(:crypto.strong_rand_bytes(4)))

    wellknown = %{
      "issuer" => base,
      "authorization_endpoint" => "#{base}/authorize",
      "token_endpoint" => "#{base}/token",
      "userinfo_endpoint" => "#{base}/userinfo",
      "jwks_uri" => "#{base}/jwks"
    }

    Cachex.del(:auth_provider_jwks, wellknown["jwks_uri"])

    Bypass.stub(bypass, "GET", "/.well-known/openid-configuration", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(200, Jason.encode!(wellknown))
    end)

    Bypass.stub(bypass, "GET", "/jwks", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(200, Jason.encode!(jwks()))
    end)

    Repo.insert!(%AuthConfig{
      name: name,
      client_id: @client_id,
      client_secret: "secret",
      discovery_url: "#{base}/.well-known/openid-configuration",
      redirect_uri:
        "#{LightningWeb.Endpoint.url()}/authenticate/#{name}/callback"
    })

    %{bypass: bypass, wellknown: wellknown, name: name}
  end

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  defp instance do
    conn = build_conn() |> from_own_page() |> get("/api/instance")
    assert conn.status == 200
    Jason.decode!(conn.resp_body)["data"]
  end

  # Signs in through the instance's provider as someone whose provider account
  # has `email`, and returns the conn after the provider sends them back.
  defp sign_in_with_provider(%{bypass: bypass, wellknown: wellknown}, email) do
    assert [%{"start_url" => start_url} = entry] =
             Enum.filter(
               instance()["sign_in_providers"],
               &(&1["kind"] == "external")
             )

    assert is_binary(entry["name"])

    %URI{path: path, query: query} = URI.parse(start_url)
    start = get(build_conn(), path <> if(query, do: "?" <> query, else: ""))

    assert start.status in [302, 303]
    [location] = get_resp_header(start, "location")
    authorize = URI.parse(location)

    assert "#{authorize.scheme}://#{authorize.host}:#{authorize.port}#{authorize.path}" ==
             wellknown["authorization_endpoint"]

    params = URI.decode_query(authorize.query || "")
    assert %{"redirect_uri" => redirect_uri, "state" => state} = params
    nonce = params["nonce"]

    claims =
      %{
        "iss" => wellknown["issuer"],
        "aud" => @client_id,
        "sub" => "subject-" <> Ecto.UUID.generate(),
        "exp" => System.system_time(:second) + 3600,
        "iat" => System.system_time(:second),
        "email" => email,
        "email_verified" => true
      }
      |> then(&if(nonce, do: Map.put(&1, "nonce", nonce), else: &1))

    Bypass.stub(bypass, "POST", "/token", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(
        200,
        Jason.encode!(%{
          "access_token" => "access-token",
          "token_type" => "Bearer",
          "id_token" => sign_id_token(claims)
        })
      )
    end)

    Bypass.stub(bypass, "GET", "/userinfo", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(
        200,
        Jason.encode!(%{"sub" => claims["sub"], "email" => email})
      )
    end)

    callback = URI.parse(redirect_uri)
    query = URI.encode_query(%{"code" => "callback-code", "state" => state})

    start
    |> recycle()
    |> get(callback.path <> "?" <> query)
  end

  describe "with a provider" do
    setup :provider

    @tag story: "ACCESS-05", story_line: "story"
    test "ACCESS-05 story user logs in through an external identity provider",
         context do
      user = insert(:user)

      conn = sign_in_with_provider(context, user.email)

      session = conn |> follow() |> get("/api/session")
      assert session.status == 200
      user_id = user.id

      assert %{"state" => "signed_in", "user_id" => ^user_id} =
               Jason.decode!(session.resp_body)["data"]
    end

    @tag story: "ACCESS-05", story_line: "scen:record.scheduled_for_deletion"
    test "ACCESS-05 scen:record.scheduled_for_deletion login is refused",
         context do
      user =
        insert(:user,
          scheduled_deletion:
            DateTime.utc_now()
            |> DateTime.add(7 * 86_400)
            |> DateTime.truncate(:second)
        )

      conn = sign_in_with_provider(context, user.email)

      session = conn |> follow() |> get("/api/session")
      assert session.status == 401
    end

    @tag story: "ACCESS-05", story_line: "req:1"
    test "ACCESS-05 req:1 matches an existing account by email; never creates one",
         context do
      user = insert(:user)
      count = Repo.aggregate(User, :count)

      # An existing account is matched by its email.
      conn = sign_in_with_provider(context, user.email)
      session = conn |> follow() |> get("/api/session")
      assert session.status == 200
      assert Jason.decode!(session.resp_body)["data"]["user_id"] == user.id

      # An unknown email creates no account and signs no one in.
      conn = sign_in_with_provider(context, "stranger@example.com")
      refute Repo.get_by(User, email: "stranger@example.com")
      assert Repo.aggregate(User, :count) == count

      session = conn |> follow() |> get("/api/session")

      if session.status == 200 do
        data = Jason.decode!(session.resp_body)["data"]
        refute data["state"] == "signed_in"
        assert is_nil(data["user_id"])
      else
        assert session.status == 401
      end
    end
  end

  @tag story: "ACCESS-05", story_line: "scen:instance.feature_off"
  test "ACCESS-05 scen:instance.feature_off no identity provider is offered" do
    assert instance()["sign_in_providers"] == []
  end
end
