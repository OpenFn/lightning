defmodule LightningWeb.API.VersionsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  # Versions share controllers, so a v3 route answers with v2's view unless
  # its controller swaps in a v3 one (`plug LightningWeb.API.Version`).
  test "every /api/v3 route's controller swaps in a V3 view", %{conn: conn} do
    token =
      Lightning.Accounts.generate_api_token(insert(:user, role: :superuser))

    conn =
      conn
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")

    routes =
      for %{verb: verb, path: "/api/v3/" <> _ = path, plug: controller}
          when verb != :* <- Phoenix.Router.routes(LightningWeb.Router),
          do: {verb, path, controller}

    assert routes != []

    for {verb, path, controller} <- routes do
      url = Regex.replace(~r/:[a-z_]+/, path, fn _ -> Ecto.UUID.generate() end)
      conn = dispatch(conn, @endpoint, verb, url, "{}")
      view = conn.private[:phoenix_view]["json"]

      assert inspect(view) =~ ~r/^LightningWeb\.API\.V3\.\w+JSON$/,
             "#{verb |> to_string() |> String.upcase()} #{path} answers " <>
               "with #{inspect(view)}. Give #{inspect(controller)} " <>
               "`plug LightningWeb.API.Version, v3: LightningWeb.API.V3.<Name>JSON` " <>
               "as its first plug."
    end
  end
end
