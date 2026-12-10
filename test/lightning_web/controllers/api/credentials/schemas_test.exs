defmodule LightningWeb.API.Credentials.SchemasTest do
  @moduledoc """
  The credential types and their schemas, which say which fields a
  credential's body takes for the chosen adaptor.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.AdaptorTestHelpers

  setup :isolated_adaptors

  setup %{conn: conn} do
    seed_credential_schema("postgresql")

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> with_pat(insert(:user))}
  end

  test "lists raw and every adaptor with a schema", %{conn: conn} do
    names =
      conn
      |> get(~p"/api/credential_schemas")
      |> json_response(200)
      |> Map.fetch!("data")

    assert %{"name" => "raw", "title" => "Raw JSON"} in names

    assert %{"name" => "@openfn/language-postgresql", "title" => "postgresql"} in names
  end

  test "reads one schema by short or full name, whose fields the body must match",
       %{conn: conn} do
    data =
      conn
      |> get(~p"/api/credential_schemas/postgresql")
      |> json_response(200)
      |> Map.fetch!("data")

    assert data["name"] == "@openfn/language-postgresql"
    assert %{"host" => _, "database" => _} = data["schema"]["properties"]

    encoded = URI.encode_www_form("@openfn/language-postgresql")

    assert build_conn()
           |> with_pat(insert(:user))
           |> get("/api/credential_schemas/#{encoded}")
           |> json_response(200)
           |> get_in(["data", "name"]) == "@openfn/language-postgresql"
  end

  test "raw has no schema; an unknown name is 404", %{conn: conn} do
    assert conn
           |> get(~p"/api/credential_schemas/raw")
           |> json_response(200) == %{
             "data" => %{"name" => "raw", "title" => "Raw JSON", "schema" => nil}
           }

    build_conn()
    |> put_req_header("accept", "application/json")
    |> with_pat(insert(:user))
    |> get(~p"/api/credential_schemas/no-such-adaptor")
    |> assert_problem(404, :not_found)
  end

  test "answers 503 while the catalogue can't answer", %{conn: conn} do
    Mimic.stub(Lightning.Adaptors, :packages, fn -> {:error, :not_ready} end)

    conn
    |> get(~p"/api/credential_schemas")
    |> assert_problem(503, :not_ready)
  end
end
