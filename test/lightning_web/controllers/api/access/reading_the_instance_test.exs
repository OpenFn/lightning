defmodule LightningWeb.API.Access.ReadingTheInstanceTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.AuthProviders.AuthConfig
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Repo

  defp flags(flags) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Keyword.get(flags, flag, ConfigAPI.check_flag?(flag))
    end)
  end

  defp read(conn), do: conn |> get(~p"/api/instance") |> json_response(200)

  defp expected(overrides) do
    release = Lightning.release()

    Map.merge(
      %{
        "needs_setup" => false,
        "allow_signup" => false,
        "url" => LightningWeb.Endpoint.url(),
        "release" => %{
          "label" => release[:label],
          "commit" => release[:commit],
          "image_tag" => release[:image_tag],
          "branch" => release[:branch]
        },
        "admin_email" => nil,
        "purge_deleted_after_days" =>
          Lightning.Config.purge_deleted_after_days(),
        "sign_in_providers" => [],
        "ai_assistant" => Lightning.AiAssistant.enabled?(),
        "github_sync" => Lightning.VersionControl.github_enabled?()
      },
      overrides
    )
  end

  describe "an instance with no superuser" do
    @describetag create_initial_user: false

    test "needs setting up while first setup is allowed" do
      flags(allow_first_setup: true)

      assert read(build_conn()) == %{
               "data" => expected(%{"needs_setup" => true})
             }
    end

    test "doesn't offer setup when first setup is off, as with a service account" do
      flags(allow_first_setup: false)

      assert read(build_conn()) == %{"data" => expected(%{})}
    end
  end

  test "says whether sign-up is offered" do
    for allowed <- [true, false] do
      flags(allow_first_setup: true, allow_signup: allowed)

      assert read(build_conn()) == %{
               "data" => expected(%{"allow_signup" => allowed})
             }
    end
  end

  test "offers the instance's sign-in provider, and none when it has none" do
    assert read(build_conn())["data"]["sign_in_providers"] == []

    Repo.insert!(%AuthConfig{
      name: "keycloak",
      client_id: "lightning",
      client_secret: "secret",
      discovery_url: "https://sso.example.org/.well-known/openid-configuration",
      redirect_uri:
        "https://lightning.example.org/authenticate/keycloak/callback"
    })

    assert read(build_conn())["data"]["sign_in_providers"] == [
             %{
               "name" => "keycloak",
               "kind" => "external",
               "start_url" => url(~p"/authenticate/keycloak")
             }
           ]
  end

  test "gives the support address only to a signed-in person" do
    conn = session_conn(build_conn(), insert(:user))

    assert read(conn)["data"]["admin_email"] ==
             Lightning.Config.instance_admin_email()
  end
end
