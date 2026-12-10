defmodule LightningWeb.API.Credentials.SchemasTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.AdaptorTestHelpers

  setup [:assign_bearer_for_api]

  setup %{conn: conn} = context do
    isolated_adaptors(context)
    seed_credential_schema("dhis2")
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "lists raw and every adaptor with a credential schema", %{conn: conn} do
    Mimic.stub(Lightning.Adaptors, :packages, fn ->
      {:ok,
       [
         %Lightning.Adaptors.Package{
           name: "@openfn/language-http",
           has_schema: true
         },
         %Lightning.Adaptors.Package{
           name: "@openfn/language-common",
           has_schema: false
         }
       ]}
    end)

    assert json_response(get(conn, ~p"/api/credential_schemas"), 200) == %{
             "data" => [
               %{"name" => "raw", "title" => "raw"},
               %{"name" => "@openfn/language-http", "title" => "http"}
             ]
           }
  end

  test "reads one schema by package or short name, whose fields a body must match",
       %{conn: conn} do
    for name <- ["dhis2", "@openfn/language-dhis2"] do
      conn = get(conn, "/api/credential_schemas/#{URI.encode_www_form(name)}")

      assert %{
               "data" => %{
                 "name" => "@openfn/language-dhis2",
                 "title" => "dhis2",
                 "schema" => %{"properties" => properties}
               }
             } = json_response(conn, 200)

      assert Map.has_key?(properties, "username")
    end
  end

  test "an unknown schema is not found, and an unloaded catalogue is not ready",
       %{
         conn: conn
       } do
    conn
    |> get(~p"/api/credential_schemas/nope")
    |> assert_problem(404, :not_found, [])

    Mimic.stub(Lightning.Adaptors, :packages, fn -> {:error, :not_ready} end)

    conn
    |> get(~p"/api/credential_schemas")
    |> assert_problem(503, :not_ready, [])
  end
end
