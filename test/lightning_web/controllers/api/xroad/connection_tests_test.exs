defmodule LightningWeb.API.XRoad.ConnectionTestsTest do
  use LightningWeb.ConnCase, async: true

  import ExUnit.CaptureLog
  import Lightning.Factories
  import Lightning.XRoadHelpers
  import LightningWeb.API.ProblemHelpers

  @consumer "/r1/MG-TEST/GOV/OPENFN-CONSUMER/management-subsystem"
  @service_id "MG-TEST/GOV/OPENFN-CONSUMER/management-subsystem/check"
  # A REST call is the service's id, then the endpoint's path within it.
  @check "/r1/#{@service_id}/check"

  setup do
    bypass = Bypass.open()
    %{bypass: bypass, settings: insert_xroad_settings(bypass)}
  end

  defp test_connection(body) do
    insert(:user)
    |> as_user()
    |> post(~p"/api/organization/xroad/connection_tests", Jason.encode!(body))
  end

  defp attributes(conn) do
    assert %{
             "data" => %{
               "type" => "connection_tests",
               "attributes" => attributes
             }
           } =
             json_response(conn, 200)

    assert {:ok, _at, 0} = DateTime.from_iso8601(attributes["tested_at"])
    Map.delete(attributes, "tested_at")
  end

  defp grant(bypass, endpoints) do
    answer(bypass, @consumer <> "/allowedMethods", %{
      "service" => [
        service("OPENFN-CONSUMER", "management-subsystem", "check", endpoints)
      ]
    })
  end

  describe "testing" do
    test "a granted service that answers is ok, after one GET to its first GET endpoint",
         %{bypass: bypass} do
      grant(bypass, [
        {"POST", "/check"},
        {"GET", "/check/{id}"},
        {"GET", "/check"}
      ])

      Bypass.expect_once(bypass, "GET", @check, fn conn ->
        assert Plug.Conn.get_req_header(conn, "x-road-client") == [client_id()]
        Plug.Conn.resp(conn, 200, ~s({"status":"ok"}))
      end)

      assert test_connection(%{service_id: @service_id}) |> attributes() == %{
               "ok" => true,
               "message" =>
                 "X-Road delivered the call, and the service answered with HTTP 200.",
               "xroad_error_type" => nil,
               "status" => 200
             }
    end

    test "a granted service with no plain GET endpoint is ok, and nothing is sent to it",
         %{bypass: bypass} do
      grant(bypass, [{"POST", "/check"}, {"GET", "/check/{id}"}, {"*", "*"}])

      assert test_connection(%{service_id: @service_id}) |> attributes() == %{
               "ok" => true,
               "message" =>
                 "OpenFn's subsystem is granted this service. It has no GET endpoint Lightning can call without parameters, so nothing was sent to it.",
               "xroad_error_type" => nil,
               "status" => 200
             }
    end

    test "a service OpenFn's subsystem isn't granted is not ok, and isn't called",
         %{bypass: bypass} do
      answer(bypass, @consumer <> "/allowedMethods", %{"service" => []})

      assert test_connection(%{service_id: @service_id}) |> attributes() == %{
               "ok" => false,
               "message" =>
                 "OpenFn's subsystem isn't granted this service. Its provider has to allow OpenFn's subsystem on their Security Server.",
               "xroad_error_type" => nil,
               "status" => 200
             }
    end

    test "a service that fails behind X-Road is not ok", %{bypass: bypass} do
      grant(bypass, [{"GET", "/check"}])
      answer(bypass, @check, "boom", 503)

      assert test_connection(%{service_id: @service_id}) |> attributes() == %{
               "ok" => false,
               "message" =>
                 "X-Road delivered the call, but the service failed with HTTP 503.",
               "xroad_error_type" => nil,
               "status" => 503
             }
    end

    test "each X-Road refusal says in plain words what it means, and logs X-Road's detail id",
         %{bypass: bypass} do
      grant(bypass, [{"GET", "/check"}])

      for {type, message} <- [
            {"server.clientproxy.ssl_authentication_failed",
             "Your Security Server didn't accept OpenFn's connection. OpenFn's subsystem expects a TLS client certificate it trusts: check the subsystem's connection type and the certificate on both sides."},
            {"server.serverproxy.access_denied",
             "The provider's Security Server refused the call: OpenFn's subsystem isn't allowed to use this service."},
            {"Server.ServerProxy.AccessDenied",
             "The provider's Security Server refused the call: OpenFn's subsystem isn't allowed to use this service."},
            {"server.serverproxy.unknown_host",
             "The provider's Security Server couldn't find the host of the system behind this service. The provider needs to check the service's address."},
            {"server.serverproxy.io_error",
             "The provider's Security Server couldn't connect to the system behind this service, for example because a TLS handshake failed. The provider needs to check the service's address and certificate."},
            {"server.serverproxy.service_disabled",
             "X-Road refused the call (server.serverproxy.service_disabled): Refused"}
          ] do
        answer(bypass, @check, refusal(type), 500)

        log =
          capture_log(fn ->
            assert test_connection(%{service_id: @service_id}) |> attributes() ==
                     %{
                       "ok" => false,
                       "message" => message,
                       "xroad_error_type" => type,
                       "status" => 500
                     }
          end)

        assert log =~ "detail=3f8a0c4e-detail"
      end
    end

    test "a refusal of allowedMethods itself is reported the same way", %{
      bypass: bypass
    } do
      answer(
        bypass,
        @consumer <> "/allowedMethods",
        refusal("server.clientproxy.ssl_authentication_failed"),
        401
      )

      assert %{
               "ok" => false,
               "xroad_error_type" =>
                 "server.clientproxy.ssl_authentication_failed",
               "status" => 401
             } =
               test_connection(%{service_id: @service_id}) |> attributes()
    end

    test "a Security Server that doesn't answer is not ok", %{bypass: bypass} do
      Bypass.down(bypass)

      assert test_connection(%{service_id: @service_id}) |> attributes() == %{
               "ok" => false,
               "message" =>
                 "Lightning couldn't connect to your Security Server.",
               "xroad_error_type" => nil,
               "status" => nil
             }
    end
  end

  describe "refusals" do
    test "a service_id that isn't an X-Road service id is a 422, and nothing is called",
         %{bypass: bypass} do
      Bypass.down(bypass)

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/service_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{service_id: "MG-TEST/GOV/OPENFN-CONSUMER/management-subsystem"},
             [
               %{
                 "pointer" => "#/service_id",
                 "code" => "format",
                 "detail" => "is not INSTANCE/CLASS/MEMBER/SUBSYSTEM/SERVICE"
               }
             ]},
            {%{service_id: "MG-TEST/GOV/OPENFN-CONSUMER/..//check"},
             [
               %{
                 "pointer" => "#/service_id",
                 "code" => "format",
                 "detail" => "is not INSTANCE/CLASS/MEMBER/SUBSYSTEM/SERVICE"
               }
             ]},
            {%{service_id: @service_id, path: "/admin"},
             [
               %{
                 "pointer" => "#/path",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        body |> test_connection() |> assert_problem(422, :invalid, entries)
      end
    end

    test "answers not_found when no setting is made", %{settings: settings} do
      Lightning.Repo.delete!(settings)

      %{service_id: @service_id}
      |> test_connection()
      |> assert_problem(404, :not_found, [])
    end
  end
end
