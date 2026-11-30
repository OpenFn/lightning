defmodule LightningWeb.API.XRoad.SettingsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Lightning.XRoadHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo
  alias Lightning.XRoad
  alias Lightning.XRoad.Settings

  setup do
    %{bypass: Bypass.open()}
  end

  defp body(overrides \\ %{}) do
    Map.merge(
      %{
        "security_server_url" => "https://ss-test.operator.xroad.digital.gov.mg",
        "client_id" => client_id(),
        "member_name" => "OpenFn"
      },
      overrides
    )
  end

  defp put_settings(conn, body),
    do: put(conn, ~p"/api/organization/xroad", Jason.encode!(body))

  defp identity(%Settings{} = s, overrides \\ %{}) do
    %{
      "type" => "xroad_identities",
      "id" => s.id,
      "attributes" =>
        Map.merge(
          %{
            "instance" => "MG-TEST",
            "member_class" => "GOV",
            "member_code" => "OPENFN-PROVIDER",
            "member_name" => s.member_name,
            "client_id" => client_id(),
            "subsystems" => [
              %{
                "code" => "subsystem-test",
                "description" => nil,
                "openfn" => true
              }
            ],
            "certificates" => [],
            "security_servers" => [
              %{
                "id" => s.id,
                "code" => URI.parse(s.security_server_url).host,
                "address" => s.security_server_url,
                "version" => nil,
                "enabled" => true,
                "last_seen_at" =>
                  s.last_seen_at && DateTime.to_iso8601(s.last_seen_at)
              }
            ],
            "tls_cert" => s.tls_cert,
            "has_tls_key" => s.tls_key != nil,
            "updated_at" => DateTime.to_iso8601(s.updated_at)
          },
          overrides
        )
    }
  end

  describe "reading" do
    test "anyone signed in reads the setting", %{bypass: bypass} do
      settings = insert_xroad_settings(bypass)

      conn = get(as_user(insert(:user)), ~p"/api/organization/xroad")

      assert json_response(conn, 200) == %{"data" => identity(settings)}
    end

    test "answers not_found when no setting is made" do
      insert(:user)
      |> as_user()
      |> get(~p"/api/organization/xroad")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "writing" do
    test "a superuser makes the setting, and a repeat replaces it with nothing changed" do
      conn = as_user(insert(:user, role: :superuser))

      created = put_settings(conn, body())
      settings = XRoad.get_settings()
      assert json_response(created, 201) == %{"data" => identity(settings)}

      again = put_settings(conn, body())
      assert json_response(again, 200) == %{"data" => identity(settings)}
      assert XRoad.get_settings().updated_at == settings.updated_at
    end

    test "the service account with organizations:write makes the setting", %{
      conn: conn
    } do
      {conn, _account} = with_service_account(conn, ["organizations:write"])

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_settings(body())

      assert %{"data" => %{"attributes" => %{"client_id" => _}}} =
               json_response(conn, 201)
    end

    test "stores the TLS key encrypted, never returns it, and keeps it when a replace leaves it out" do
      {cert, key} = pem_pair()
      conn = as_user(insert(:user, role: :superuser))

      created = put_settings(conn, body(%{"tls_cert" => cert, "tls_key" => key}))
      response = json_response(created, 201)

      assert response["data"]["attributes"]["has_tls_key"] == true
      assert response["data"]["attributes"]["tls_cert"] == cert
      refute created.resp_body =~ "PRIVATE KEY"

      %{rows: [[stored]]} = Repo.query!("SELECT tls_key FROM xroad_settings")
      refute stored =~ "PRIVATE KEY"

      replaced =
        conn
        |> put_settings(
          body(%{"member_name" => "OpenFn Madagascar", "tls_cert" => cert})
        )
        |> json_response(200)

      assert replaced["data"]["attributes"]["has_tls_key"] == true
      assert XRoad.get_settings().tls_key == key
      refute inspect(XRoad.get_settings()) =~ "PRIVATE KEY"

      read = get(as_user(insert(:user)), ~p"/api/organization/xroad")
      refute read.resp_body =~ "PRIVATE KEY"

      refute Map.has_key?(
               json_response(read, 200)["data"]["attributes"],
               "tls_key"
             )
    end

    test "sending both TLS fields as null stops presenting a certificate" do
      {cert, key} = pem_pair()
      conn = as_user(insert(:user, role: :superuser))
      put_settings(conn, body(%{"tls_cert" => cert, "tls_key" => key}))

      cleared =
        conn
        |> put_settings(body(%{"tls_cert" => nil, "tls_key" => nil}))
        |> json_response(200)

      assert %{"tls_cert" => nil, "has_tls_key" => false} =
               cleared["data"]["attributes"]
    end
  end

  describe "refusals" do
    test "a body Lightning can't read is a 422 naming each field" do
      conn = as_user(insert(:user, role: :superuser))

      for {sent, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/client_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               },
               %{
                 "pointer" => "#/member_name",
                 "code" => "required",
                 "detail" => "can't be blank"
               },
               %{
                 "pointer" => "#/security_server_url",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {body(%{
               "security_server_url" => "ftp://ss.example.org",
               "client_id" => "MG-TEST/GOV/../x"
             }),
             [
               %{
                 "pointer" => "#/client_id",
                 "code" => "format",
                 "detail" => "is not INSTANCE/CLASS/MEMBER/SUBSYSTEM"
               },
               %{
                 "pointer" => "#/security_server_url",
                 "code" => "format",
                 "detail" => "is not an http or https URL"
               }
             ]},
            {body(%{"tls_cert" => "not a pem", "tls_key" => "nor this"}),
             [
               %{
                 "pointer" => "#/tls_cert",
                 "code" => "format",
                 "detail" => "is not a PEM certificate"
               },
               %{
                 "pointer" => "#/tls_key",
                 "code" => "format",
                 "detail" => "is not a PEM private key"
               }
             ]},
            {body(%{"tls_cert" => elem(pem_pair(), 0)}),
             [
               %{
                 "pointer" => "#/tls_key",
                 "code" => "required",
                 "detail" => "is needed with tls_cert"
               }
             ]},
            {body(%{"tls_key" => elem(pem_pair(), 1)}),
             [
               %{
                 "pointer" => "#/tls_cert",
                 "code" => "required",
                 "detail" => "is needed with tls_key"
               }
             ]},
            {body(%{"path" => "/anything"}),
             [
               %{
                 "pointer" => "#/path",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        conn
        |> put_settings(sent)
        |> assert_problem(422, :invalid, entries)
      end

      assert XRoad.get_settings() == nil
    end

    test "a replace that loses its setting to another request is concurrent_edit",
         %{bypass: bypass} do
      settings = insert_xroad_settings(bypass)

      # Another request removes it after this one has read it.
      test_pid = self()
      handler = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler,
        [:lightning, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == test_pid and meta.source == "xroad_settings" and
               String.starts_with?(meta.query, "SELECT") do
            :telemetry.detach(handler)
            Repo.delete!(settings)
          end
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      insert(:user, role: :superuser)
      |> as_user()
      |> put_settings(body(%{"member_name" => "Renamed"}))
      |> assert_problem(409, :concurrent_edit, [])

      assert XRoad.get_settings() == nil
    end
  end

  describe "who may reach it" do
    test "only a superuser or the service account may change it; anyone signed in may read",
         %{conn: conn, bypass: bypass} do
      insert_xroad_settings(bypass)
      person = as_user(insert(:user))

      person
      |> put_settings(body(%{"member_name" => "Taken over"}))
      |> assert_problem(403, :forbidden, [])

      assert XRoad.get_settings().member_name == "OpenFn"

      {without_grant, _account} = with_service_account(conn, ["projects:write"])

      for request <- [
            &get(&1, ~p"/api/organization/xroad"),
            &put_settings(&1, body()),
            &get(&1, ~p"/api/organization/xroad/directory"),
            &post(&1, ~p"/api/organization/xroad/connection_tests", "{}")
          ] do
        without_grant
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json")
        |> request.()
        |> assert_problem(403, :insufficient_scope, [])
      end
    end
  end
end
