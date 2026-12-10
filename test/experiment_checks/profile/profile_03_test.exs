Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile03Test do
  @moduledoc """
  PROFILE-03: User can change their password.

  Spec: `PATCH /api/users/:id` with `password`, on your own id, with a session
  token stepped up (the spec's form of "requires the current password": the
  person re-enters it to step up). It ends every other session, keeping the
  one that sent it, and revokes their personal access tokens. A session that
  hasn't stepped up answers 403 `step_up_required`; a personal access token
  answers 403 `forbidden`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @new_password "a brand new password 42"

  @tag story: "PROFILE-03", story_line: "story"
  test "PROFILE-03 story a user changes their password" do
    user = confirmed_user()
    session = user |> signed_in!() |> stepped_up!()

    resp =
      sreq(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "password" => @new_password
        })
      )

    assert resp.status == 200

    {new_pw, _} = sign_in(user, password: @new_password)
    assert new_pw.status == 201

    {old_pw, _} = sign_in(user)
    assert old_pw.status == 401
    assert error_code(old_pw) == "invalid_credentials"
  end

  @tag story: "PROFILE-03", story_line: "req:1"
  test "PROFILE-03 req:1 requires the current password" do
    user = confirmed_user()
    before = reload_user(user).hashed_password

    session = signed_in!(user)
    age_tokens(user)

    resp =
      sreq(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "password" => @new_password
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "step_up_required"

    # A wrong current password doesn't step the session up.
    {bad_step_up, session} = step_up(session, "not the password at all")
    refute bad_step_up.status in 200..299

    resp =
      sreq(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "password" => @new_password
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "step_up_required"
    assert reload_user(user).hashed_password == before
  end

  @tag story: "PROFILE-03", story_line: "req:2"
  test "PROFILE-03 req:2 revokes all other sessions and personal access tokens" do
    user = confirmed_user()
    token = pat(user)
    other_session = signed_in!(user)
    session = user |> signed_in!() |> stepped_up!()

    assert bearer(token, :get, "/api/me").status == 200
    assert sreq(other_session, :get, "/api/me").status == 200

    {resp, session} =
      session_call(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "password" => @new_password
        })
      )

    assert resp.status == 200

    assert bearer(token, :get, "/api/me").status == 401
    assert sreq(other_session, :get, "/api/me").status == 401
    assert sreq(session, :get, "/api/me").status == 200
  end

  @tag story: "PROFILE-03", story_line: "cross:auth.missing_grant"
  test "PROFILE-03 cross:auth.missing_grant a personal access token can't change the password" do
    user = confirmed_user()
    before = reload_user(user).hashed_password

    resp =
      bearer(
        pat(user),
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "password" => @new_password
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert reload_user(user).hashed_password == before
  end
end
