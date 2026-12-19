defmodule LightningWeb.API.RegistrationControllerTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers
  import Mox

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "create with no extension is 501 not_implemented", %{conn: conn} do
    conn = post(conn, ~p"/api/users/register")

    assert_problem(conn, 501, :not_implemented, [])
  end

  @tag api_version: "2026-12-01"
  test "create with no extension is refused as the spec describes it", %{
    conn: conn
  } do
    conn = post(conn, ~p"/api/users/register")

    assert_problem(conn, 501, :not_implemented, [])
    assert_spec_response(conn, 501)
  end

  test "create with valid extension", %{conn: conn} do
    defmodule LightningWeb.API.TestRegistrationController do
      use Phoenix.Controller,
        formats: [:html, :json]

      def create(conn, _params) do
        conn |> put_status(200) |> json(%{message: "Hello, World!"})
      end
    end

    stub(Lightning.MockConfig, :get_extension_mod, fn _ ->
      LightningWeb.API.TestRegistrationController
    end)

    conn = post(conn, ~p"/api/users/register")

    assert json_response(conn, 200) == %{"message" => "Hello, World!"}
  end
end
