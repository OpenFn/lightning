defmodule LightningWeb.API.VersionsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias LightningWeb.API.SpecHelpers
  alias LightningWeb.API.Version

  @header "lightning-api-version"
  @latest List.last(Version.released())
  @unreleased %{
    "header" => @header,
    "code" => "not_supported",
    "detail" =>
      "must be one of #{Enum.map_join(Version.released(), ", ", &Date.to_iso8601/1)}"
  }

  setup %{conn: conn} do
    token =
      Lightning.Accounts.generate_api_token(insert(:user, role: :superuser))

    %{
      conn:
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
    }
  end

  test "every bearer API route answers with the version it was asked for",
       %{conn: conn} do
    routes =
      for %{verb: verb, path: "/api/" <> _ = path}
          when verb != :* <- Phoenix.Router.routes(LightningWeb.Router),
          route_pipeline(verb, path) == [:person_or_service_account_api],
          do: {verb, path}

    assert routes != []

    conn = put_req_header(conn, @header, Date.to_iso8601(@latest))

    for {verb, path} <- routes do
      url = Regex.replace(~r/:[a-z_]+/, path, fn _ -> Ecto.UUID.generate() end)
      conn = dispatch(conn, @endpoint, verb, url, "{}")

      assert get_resp_header(conn, @header) == [Date.to_iso8601(@latest)],
             "#{verb |> to_string() |> String.upcase()} #{path}"
    end
  end

  describe "the Lightning-API-Version header" do
    test "is 2022-03-01 when the request sends none, and echoed either way",
         %{conn: conn} do
      for {sent, answered} <- [
            {nil, "2022-03-01"},
            {"2022-03-01", "2022-03-01"},
            {"2026-12-01", "2026-12-01"}
          ] do
        conn =
          if sent, do: put_req_header(conn, @header, sent), else: conn

        conn = get(conn, ~p"/api/projects")

        assert conn.status == 200, inspect(sent)
        assert get_resp_header(conn, @header) == [answered]
        assert get_resp_header(conn, "vary") == [@header]
      end
    end

    test "is 400 for any date that isn't released, or anything that isn't one",
         %{conn: conn} do
      for sent <- ["2025-01-01", "2027-04-01", "2022-3-1", "3", "latest", ""] do
        conn = conn |> put_req_header(@header, sent) |> get(~p"/api/projects")

        assert_problem(conn, 400, :invalid_header, [
          @unreleased
        ])

        assert get_resp_header(conn, @header) == [], sent
        assert get_resp_header(conn, "vary") == [@header]
      end
    end

    test "is added to the vary an allowed Origin brings, not put in its place",
         %{conn: conn} do
      Mox.stub(Lightning.MockConfig, :cors_origin, fn ->
        ["https://app.example.com"]
      end)

      conn =
        conn
        |> put_req_header("origin", "https://app.example.com")
        |> get(~p"/api/projects")

      assert conn.status == 200

      assert get_resp_header(conn, "vary") == ["Origin, #{@header}"]
    end

    test "is 400 for a date that isn't released on the session routes too" do
      for verb <- [:get, :post, :delete] do
        conn =
          build_conn()
          |> LightningWeb.API.SessionHelpers.from_own_page()
          |> put_req_header(@header, "2025-01-01")
          |> dispatch(@endpoint, verb, ~p"/api/session", "{}")

        assert_problem(conn, 400, :invalid_header, [@unreleased])
        SpecHelpers.assert_spec_response(conn, 400)
      end
    end

    test "is 400 before the token is checked", %{conn: conn} do
      conn
      |> delete_req_header("authorization")
      |> put_req_header(@header, "2025-01-01")
      |> get(~p"/api/projects")
      |> assert_problem(400, :invalid_header, [
        @unreleased
      ])
    end
  end

  test "a route a version adds is 404 to an earlier version", %{conn: conn} do
    for {{verb, route}, _added} <- SpecHelpers.added_routes() do
      path = String.replace(route, ~r/:\w+/, Ecto.UUID.generate())

      conn
      |> dispatch(@endpoint, verb, path, "{}")
      |> assert_problem(404, :not_found, [])
    end
  end

  test "since?/2 is true for the date itself and every later version" do
    for {version, expected} <- [
          {~D[2022-03-01], false},
          {~D[2026-12-01], true}
        ] do
      conn = %Plug.Conn{private: %{api_version: version}}
      assert Version.since?(conn, ~D[2026-12-01]) == expected, inspect(version)
    end
  end

  test "~V refuses, when the code compiles, a date that isn't released" do
    for date <- ["2027-04-01", "2026-12-1", "latest"] do
      assert_raise CompileError, ~r/is not a released API version/, fn ->
        Code.eval_string("import LightningWeb.API.Version; ~V[#{date}]")
      end
    end

    assert {~D[2026-12-01], _} =
             Code.eval_string("import LightningWeb.API.Version; ~V[2026-12-01]")
  end

  defp route_pipeline(verb, path) do
    method = verb |> to_string() |> String.upcase()
    planted = Regex.replace(~r/:[a-z_]+/, path, "x")

    case Phoenix.Router.route_info(LightningWeb.Router, method, planted, "") do
      %{pipe_through: pipeline} -> pipeline
      :error -> nil
    end
  end
end
