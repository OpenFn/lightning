Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile12Test do
  @moduledoc """
  PROFILE-12: User can opt in to experimental features.

  Spec: `PATCH /api/users/:id` on your own id with `experimental_features`
  (`true` or `false`), with either a personal access token or a session token.
  It is read back as `experimental_features` on `GET /api/me`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-12", story_line: "story"
  test "PROFILE-12 story a user opts in to experimental features" do
    user = confirmed_user()
    session = signed_in!(user)

    me = sreq(session, :get, "/api/me")
    assert me.status == 200
    assert user_field(me, "experimental_features") == false

    resp =
      bearer(
        pat(user),
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "experimental_features" => true
        })
      )

    assert resp.status == 200

    me = sreq(session, :get, "/api/me")
    assert me.status == 200
    assert user_field(me, "experimental_features") == true

    # And back out again, with the session this time.
    resp =
      sreq(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "experimental_features" => false
        })
      )

    assert resp.status == 200

    assert user_field(sreq(session, :get, "/api/me"), "experimental_features") ==
             false
  end

  @tag story: "PROFILE-12", story_line: "cross:auth.missing_grant"
  test "PROFILE-12 cross:auth.missing_grant a token without the grant can't opt in" do
    user = confirmed_user()

    resp =
      bearer(
        sync_token(),
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "experimental_features" => true
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "insufficient_scope"

    me = user |> signed_in!() |> sreq(:get, "/api/me")
    assert user_field(me, "experimental_features") == false
  end
end
