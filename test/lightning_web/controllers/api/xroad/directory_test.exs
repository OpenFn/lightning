defmodule LightningWeb.API.XRoad.DirectoryTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.XRoadHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.XRoad

  @consumer "/r1/MG-TEST/GOV/OPENFN-CONSUMER/management-subsystem"
  @registry "/r1/MG-TEST/GOV/CIVIL-REGISTRY/births"

  setup do
    bypass = Bypass.open()
    %{bypass: bypass, settings: insert_xroad_settings(bypass)}
  end

  defp read(query \\ "") do
    insert(:user)
    |> as_user()
    |> get("/api/organization/xroad/directory" <> query)
  end

  # Two members with a subsystem each, and OpenFn's own subsystem, which the
  # directory leaves out.
  defp clients_json do
    %{
      "member" => [
        client_entry("GOV", "OPENFN-CONSUMER", "OpenFn Consumer"),
        client_entry(
          "GOV",
          "OPENFN-CONSUMER",
          "OpenFn Consumer",
          "management-subsystem"
        ),
        client_entry("GOV", "CIVIL-REGISTRY", "Civil Registry"),
        client_entry("GOV", "CIVIL-REGISTRY", "Births register", "births"),
        client_entry("GOV", "OPENFN-PROVIDER", "OpenFn"),
        client_entry("GOV", "OPENFN-PROVIDER", "OpenFn", "subsystem-test")
      ]
    }
  end

  defp clients_xml do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <ns2:clientList xmlns:ns2="http://x-road.eu/xsd/xroad.xsd" xmlns:id="http://x-road.eu/xsd/identifiers">
      <ns2:member>
        <ns2:id id:objectType="MEMBER">
          <id:xRoadInstance>MG-TEST</id:xRoadInstance>
          <id:memberClass>GOV</id:memberClass>
          <id:memberCode>OPENFN-CONSUMER</id:memberCode>
        </ns2:id>
        <ns2:name>OpenFn Consumer</ns2:name>
      </ns2:member>
      <ns2:member>
        <ns2:id id:objectType="SUBSYSTEM">
          <id:xRoadInstance>MG-TEST</id:xRoadInstance>
          <id:memberClass>GOV</id:memberClass>
          <id:memberCode>OPENFN-CONSUMER</id:memberCode>
          <id:subsystemCode>management-subsystem</id:subsystemCode>
        </ns2:id>
        <ns2:name>OpenFn Consumer</ns2:name>
      </ns2:member>
      <ns2:member>
        <ns2:id id:objectType="SUBSYSTEM">
          <id:xRoadInstance>MG-TEST</id:xRoadInstance>
          <id:memberClass>GOV</id:memberClass>
          <id:memberCode>../../etc</id:memberCode>
          <id:subsystemCode>x</id:subsystemCode>
        </ns2:id>
        <ns2:name>Not an X-Road id</ns2:name>
      </ns2:member>
    </ns2:clientList>
    """
  end

  defp check_service,
    do:
      service("OPENFN-CONSUMER", "management-subsystem", "check", [
        {"GET", "/check"}
      ])

  defp stub_consumer(bypass) do
    answer(bypass, @consumer <> "/listMethods", %{"service" => [check_service()]})

    answer(bypass, @consumer <> "/allowedMethods", %{
      "service" => [check_service()]
    })
  end

  defp consumer_member(services) do
    %{
      "id" => "GOV/OPENFN-CONSUMER",
      "name" => "OpenFn Consumer",
      "member_class" => "GOV",
      "member_code" => "OPENFN-CONSUMER",
      "subsystems" => [
        %{
          "code" => "management-subsystem",
          "description" => nil,
          "services" => services
        }
      ]
    }
  end

  defp check_listing,
    do: %{
      "code" => "check",
      "name" => "check",
      "description" => nil,
      "methods" => ["GET /check"],
      "built_with_openfn" => false,
      "allowed" => true
    }

  defp directory(settings, members, synced_at) do
    %{
      "data" => %{
        "type" => "xroad_directories",
        "id" => settings.id,
        "attributes" => %{
          "instance" => "MG-TEST",
          "synced_at" => synced_at,
          "members" => members
        }
      }
    }
  end

  describe "reading" do
    test "lists every member's subsystems and services but OpenFn's own, from JSON",
         %{bypass: bypass, settings: settings} do
      answer(bypass, "/listClients", clients_json())
      stub_consumer(bypass)

      births = [
        service(
          "CIVIL-REGISTRY",
          "births",
          "lookup",
          [{"GET", "/births/{id}"}, {"*", "/births"}],
          "OPENAPI"
        ),
        service("CIVIL-REGISTRY", "births", "register", [{"POST", "/births"}])
      ]

      answer(bypass, @registry <> "/listMethods", %{"service" => births})
      answer(bypass, @registry <> "/allowedMethods", %{"service" => []})

      answer(bypass, @registry <> "/getOpenAPI", """
      openapi: 3.0.0
      info:
        title: Birth lookup
        description: Finds a registered birth.
      """)

      body = json_response(read(), 200)

      assert body ==
               directory(
                 settings,
                 [
                   %{
                     "id" => "GOV/CIVIL-REGISTRY",
                     "name" => "Civil Registry",
                     "member_class" => "GOV",
                     "member_code" => "CIVIL-REGISTRY",
                     "subsystems" => [
                       %{
                         "code" => "births",
                         "description" => "Births register",
                         "services" => [
                           %{
                             "code" => "lookup",
                             "name" => "Birth lookup",
                             "description" => "Finds a registered birth.",
                             "methods" => ["GET /births/{id}", "ANY /births"],
                             "built_with_openfn" => false,
                             "allowed" => false
                           },
                           %{
                             "code" => "register",
                             "name" => "register",
                             "description" => nil,
                             "methods" => ["POST /births"],
                             "built_with_openfn" => false,
                             "allowed" => false
                           }
                         ]
                       }
                     ]
                   },
                   consumer_member([check_listing()])
                 ],
                 body["data"]["attributes"]["synced_at"]
               )

      assert XRoad.get_settings().last_seen_at
    end

    test "reads an older Security Server's XML, leaving out ids that aren't X-Road ids",
         %{bypass: bypass, settings: settings} do
      answer(bypass, "/listClients", clients_xml())
      stub_consumer(bypass)

      body = json_response(read(), 200)

      assert body ==
               directory(
                 settings,
                 [consumer_member([check_listing()])],
                 body["data"]["attributes"]["synced_at"]
               )
    end

    test "keeps the other subsystems when one subsystem's calls fail",
         %{bypass: bypass, settings: settings} do
      answer(bypass, "/listClients", clients_json())
      stub_consumer(bypass)

      answer(
        bypass,
        @registry <> "/listMethods",
        refusal("Server.ServerProxy.ServiceDisabled"),
        500
      )

      answer(bypass, @registry <> "/allowedMethods", %{"service" => []})

      body = json_response(read(), 200)

      assert body ==
               directory(
                 settings,
                 [
                   %{
                     "id" => "GOV/CIVIL-REGISTRY",
                     "name" => "Civil Registry",
                     "member_class" => "GOV",
                     "member_code" => "CIVIL-REGISTRY",
                     "subsystems" => [
                       %{
                         "code" => "births",
                         "description" => "Births register",
                         "services" => [],
                         "error" =>
                           "X-Road refused the call (Server.ServerProxy.ServiceDisabled): Refused"
                       }
                     ]
                   },
                   consumer_member([check_listing()])
                 ],
                 body["data"]["attributes"]["synced_at"]
               )
    end

    test "answers from the cache for five minutes, and asks again with refresh=true",
         %{bypass: bypass} do
      counter = :counters.new(1, [])

      Bypass.stub(bypass, "GET", "/listClients", fn conn ->
        :counters.add(counter, 1, 1)

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.resp(200, Jason.encode!(%{"member" => []}))
      end)

      first = json_response(read(), 200)
      assert json_response(read(), 200) == first
      assert :counters.get(counter, 1) == 1

      json_response(read("?refresh=true"), 200)
      assert :counters.get(counter, 1) == 2
    end
  end

  describe "refusals" do
    test "answers not_found when no setting is made", %{settings: settings} do
      Lightning.Repo.delete!(settings)

      read() |> assert_problem(404, :not_found, [])
    end

    test "answers security_server_unreachable when listClients fails, however it fails",
         %{bypass: bypass} do
      for type <- [
            "server.clientproxy.ssl_authentication_failed",
            "server.serverproxy.access_denied",
            "server.serverproxy.unknown_host",
            "server.serverproxy.io_error"
          ] do
        answer(bypass, "/listClients", refusal(type), 500)

        read("?refresh=true")
        |> assert_problem(502, :security_server_unreachable, [])
      end

      answer(bypass, "/listClients", "<html>Bad gateway</html>", 502)

      read("?refresh=true")
      |> assert_problem(502, :security_server_unreachable, [])

      Bypass.down(bypass)

      read("?refresh=true")
      |> assert_problem(502, :security_server_unreachable, [])
    end
  end
end
