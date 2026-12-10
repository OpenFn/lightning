Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile01Test do
  @moduledoc """
  PROFILE-01: User can change their name.

  Spec: `PATCH /api/users/:id` on your own id takes `first_name` and
  `last_name` with a personal access token or a session token (users.md,
  Update a user, planned additional scope).
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-01", story_line: "story"
  test "PROFILE-01 story a user changes their own name with a personal access token" do
    user = confirmed_user(first_name: "Ada", last_name: "Byron")
    token = pat(user)

    resp =
      bearer(
        token,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "first_name" => "Augusta",
          "last_name" => "Lovelace"
        })
      )

    assert resp.status == 200
    assert user_field(resp, "first_name") == "Augusta"
    assert user_field(resp, "last_name") == "Lovelace"

    stored = reload_user(user)
    assert stored.first_name == "Augusta"
    assert stored.last_name == "Lovelace"

    me = bearer(token, :get, "/api/me")
    assert me.status == 200
    assert user_field(me, "first_name") == "Augusta"
  end

  @tag story: "PROFILE-01", story_line: "cross:auth.missing_grant"
  test "PROFILE-01 cross:auth.missing_grant a token without the users grant is refused" do
    user = confirmed_user(first_name: "Ada")

    resp =
      bearer(
        sync_token(),
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "first_name" => "Changed"
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "insufficient_scope"
    assert reload_user(user).first_name == "Ada"
  end
end
