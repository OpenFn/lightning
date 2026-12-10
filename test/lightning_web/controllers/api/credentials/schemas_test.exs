defmodule LightningWeb.API.Credentials.SchemasTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "reading schemas" do
    setup :isolated_adaptors

    test "lists raw and the adaptors with a credential schema, leaving out OAuth adaptors",
         %{conn: conn} do
      seed_credential_schema("dhis2")
      seed_credential_schema("googlesheets")
      prime_packages_cache()

      conn = conn |> with_pat(insert(:user)) |> get(~p"/api/credential_schemas")

      assert json_response(conn, 200) == %{
               "data" => [
                 %{"name" => "@openfn/language-dhis2", "title" => "dhis2"},
                 %{"name" => "raw", "title" => "Raw JSON"}
               ]
             }
    end

    test "reads an adaptor's JSON Schema by short or full name, and the service account may",
         %{conn: conn} do
      seed_credential_schema("dhis2")

      expected =
        "test/fixtures/schemas/dhis2.json" |> File.read!() |> Jason.decode!()

      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      for {caller, name} <- [
            {with_pat(conn, insert(:user)), "dhis2"},
            {sa_conn, "%40openfn%2Flanguage-dhis2"}
          ] do
        conn = get(caller, "/api/credential_schemas/#{name}")

        assert json_response(conn, 200) == %{
                 "data" => %{
                   "name" => "@openfn/language-dhis2",
                   "title" => "dhis2",
                   "schema" => expected
                 }
               }
      end
    end

    test "raw has no schema, and an unknown name answers 404", %{conn: conn} do
      seed_ready_catalogue()
      caller = with_pat(conn, insert(:user))

      assert caller |> get(~p"/api/credential_schemas/raw") |> json_response(200) ==
               %{
                 "data" => %{
                   "name" => "raw",
                   "title" => "Raw JSON",
                   "schema" => nil
                 }
               }

      caller
      |> get(~p"/api/credential_schemas/no-such-adaptor")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "an unloaded catalogue" do
    test "answers 503 not_ready", %{conn: conn} do
      Mimic.stub(Lightning.Adaptors, :packages, fn -> {:error, :not_ready} end)

      Mimic.stub(Lightning.Adaptors, :resolve_name, fn _ ->
        {:error, :not_ready}
      end)

      caller = with_pat(conn, insert(:user))

      for path <- ["/api/credential_schemas", "/api/credential_schemas/dhis2"] do
        conn = get(caller, path)
        assert_problem(conn, 503, :not_ready, [])
        assert get_resp_header(conn, "retry-after") == ["5"]
      end
    end
  end
end
