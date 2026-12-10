defmodule LightningWeb.API.V3.Account.GithubOffTest do
  # Changes the application's GitHub settings, which every test shares.
  use LightningWeb.ConnCase, async: false

  describe "connecting GitHub" do
    test "with GitHub not set up, connecting is not offered" do
      config = Application.get_env(:lightning, :github_app)
      on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)

      Application.put_env(
        :lightning,
        :github_app,
        Keyword.merge(config,
          app_id: nil,
          cert: nil,
          client_id: nil,
          client_secret: nil
        )
      )

      body =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> get(~p"/api/v3/instance")
        |> json_response(200)

      assert body["data"]["attributes"]["github_sync"] == false
      assert body["data"]["attributes"]["github_connect_url"] == nil
    end
  end
end
