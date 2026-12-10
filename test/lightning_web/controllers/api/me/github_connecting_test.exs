defmodule LightningWeb.API.Me.GithubConnectingTest do
  # Turning GitHub off changes application config, which every test reads.
  use LightningWeb.ConnCase, async: false

  defp instance(conn),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> get(~p"/api/instance")
      |> json_response(200)

  test "an instance with GitHub set up offers the link that connects an account",
       %{conn: conn} do
    client_id =
      Keyword.fetch!(Application.fetch_env!(:lightning, :github_app), :client_id)

    assert %{"github_sync" => true, "github_connect_url" => url} =
             instance(conn)["data"]

    assert %URI{host: "github.com", path: "/login/oauth/authorize", query: query} =
             URI.parse(url)

    assert URI.decode_query(query) == %{
             "client_id" => client_id,
             "redirect_uri" =>
               "#{LightningWeb.Endpoint.url()}/oauth/github/callback"
           }
  end

  test "an instance without GitHub doesn't offer connecting one", %{conn: conn} do
    config = Application.fetch_env!(:lightning, :github_app)
    on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)

    Application.put_env(
      :lightning,
      :github_app,
      Keyword.put(config, :app_id, nil)
    )

    assert %{"github_sync" => false, "github_connect_url" => nil} =
             instance(conn)["data"]
  end
end
