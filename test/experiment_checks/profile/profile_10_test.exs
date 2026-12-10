Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile10Test do
  @moduledoc """
  PROFILE-10: User can connect their GitHub account.

  Spec: connecting is done in the browser by following `github_connect_url`
  from `GET /api/instance` (no token needed); whether it is connected is
  `github` on `GET /api/me` with a session token. `github_connect_url` is
  `null` when `github_sync` is `false`.

  Not async: the feature-off scenario changes the `:github_app` application
  environment, which is global.
  """
  use LightningWeb.ConnCase, async: false

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-10", story_line: "story"
  test "PROFILE-10 story a user is offered a GitHub connection and sees it connected" do
    resp = build_conn() |> json_req(:get, "/api/instance")
    assert resp.status == 200
    assert data(resp)["github_sync"] == true

    url = data(resp)["github_connect_url"]
    assert is_binary(url)
    assert String.starts_with?(url, "https://github.com/login/oauth/authorize")

    client_id = Application.get_env(:lightning, :github_app)[:client_id]
    assert URI.decode_query(URI.parse(url).query)["client_id"] == client_id

    # Once GitHub has sent them back, the account shows the connection.
    user =
      confirmed_user(
        github_oauth_token: %{
          "access_token" => "gho_connected",
          "token_type" => "bearer"
        }
      )

    me = user |> signed_in!() |> sreq(:get, "/api/me")
    assert me.status == 200
    assert github_connected(me) == true
  end

  @tag story: "PROFILE-10", story_line: "scen:instance.feature_off"
  test "PROFILE-10 scen:instance.feature_off not offered" do
    original = Application.get_env(:lightning, :github_app)
    on_exit(fn -> Application.put_env(:lightning, :github_app, original) end)
    Application.put_env(:lightning, :github_app, [])

    resp = build_conn() |> json_req(:get, "/api/instance")
    assert resp.status == 200
    assert data(resp)["github_sync"] == false
    assert Map.has_key?(data(resp), "github_connect_url")
    assert data(resp)["github_connect_url"] == nil
  end
end
