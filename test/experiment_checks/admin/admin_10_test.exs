Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin10Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  alias Lightning.AuthProviders.AuthConfig
  alias Lightning.Repo

  # ADMIN-10: Superuser can configure an external authentication provider.
  # Over the API: GET, PUT and DELETE /api/auth_provider with a superuser's
  # personal access token.

  defp existing_provider do
    Repo.insert!(%AuthConfig{
      name: "keycloak",
      client_id: "lightning",
      client_secret: "super-secret-value",
      discovery_url:
        "https://sso.example.org/realms/main/.well-known/openid-configuration",
      redirect_uri:
        "https://lightning.example.org/authenticate/keycloak/callback"
    })
  end

  @tag story: "ADMIN-10", story_line: "story"
  test "ADMIN-10 story a superuser reads and removes the sign-in provider" do
    existing_provider()
    superuser = insert(:user, role: :superuser)
    conn = pat_conn(superuser)

    resp = get(conn, "/api/auth_provider")

    assert %{"data" => data} = json_response(resp, 200)
    assert data["name"] == "keycloak"
    assert data["client_id"] == "lightning"

    assert data["discovery_url"] ==
             "https://sso.example.org/realms/main/.well-known/openid-configuration"

    assert is_binary(data["redirect_uri"])
    assert data["redirect_uri"] =~ "keycloak"
    refute Map.has_key?(data, "client_secret")
    refute resp.resp_body =~ "super-secret-value"

    removed = delete(conn, "/api/auth_provider")
    assert removed.status == 204
    assert Repo.all(AuthConfig) == []

    after_removal = get(conn, "/api/auth_provider")
    assert after_removal.status == 404
    assert code(after_removal) == "not_found"
  end

  @tag story: "ADMIN-10", story_line: "req:1"
  test "ADMIN-10 req:1 the configuration is checked against the provider before it is saved" do
    superuser = insert(:user, role: :superuser)

    resp =
      superuser
      |> pat_conn()
      |> put("/api/auth_provider", %{
        "name" => "unreachable",
        "discovery_url" =>
          "https://127.0.0.1:1/realms/none/.well-known/openid-configuration",
        "client_id" => "lightning",
        "client_secret" => "a-secret"
      })

    assert resp.status == 422
    assert code(resp) == "invalid"

    assert [%{"code" => "discovery_failed", "pointer" => "#/discovery_url"}] =
             Enum.map(
               body(resp)["errors"],
               &Map.take(&1, ["code", "pointer"])
             )

    assert Repo.all(AuthConfig) == []
  end

  @tag story: "ADMIN-10", story_line: "cross:auth.missing_grant"
  test "ADMIN-10 cross:auth.missing_grant a token that isn't a superuser's is refused" do
    existing_provider()

    resp =
      [
        "users:read",
        "users:write",
        "projects:write",
        "credentials:write",
        "collections:write"
      ]
      |> service_account_conn()
      |> get("/api/auth_provider")

    assert resp.status == 403
    assert code(resp) == "forbidden"
    refute resp.resp_body =~ "super-secret-value"
  end
end
