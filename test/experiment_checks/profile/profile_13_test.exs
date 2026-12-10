Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile13Test do
  @moduledoc """
  PROFILE-13: User can delete their own account.

  Spec (users.md, Delete a user, planned additional scope): a person schedules
  their own deletion with `DELETE /api/users/:id` on their own id, with a
  session token stepped up, unless they are a superuser. The user is disabled,
  signed out of every session and their access tokens revoked straight away.
  Answers 204 with no body. A superuser answers 422 `invalid` with a
  `not_allowed` entry at `path` `id`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-13", story_line: "story"
  test "PROFILE-13 story a user deletes their own account" do
    user = confirmed_user()
    session = user |> signed_in!() |> stepped_up!()

    resp = sreq(session, :delete, "/api/users/#{user.id}")
    assert resp.status == 204
    assert resp.resp_body == ""

    stored = reload_user(user)
    assert stored.scheduled_deletion != nil
  end

  @tag story: "PROFILE-13", story_line: "req:1"
  test "PROFILE-13 req:1 account is disabled and its sessions and tokens revoked at once" do
    user = confirmed_user()
    token = pat(user)
    other_session = signed_in!(user)
    session = user |> signed_in!() |> stepped_up!()

    assert bearer(token, :get, "/api/me").status == 200

    {resp, session} = session_call(session, :delete, "/api/users/#{user.id}")
    assert resp.status == 204

    stored = reload_user(user)
    assert stored.disabled == true
    assert stored.scheduled_deletion != nil

    assert bearer(token, :get, "/api/me").status == 401
    assert sreq(session, :get, "/api/me").status == 401
    assert sreq(other_session, :get, "/api/me").status == 401

    {again, _} = sign_in(user)
    assert again.status == 401
    assert error_code(again) == "invalid_credentials"
  end

  @tag story: "PROFILE-13", story_line: "scen:actor.superuser"
  test "PROFILE-13 scen:actor.superuser refused" do
    user = confirmed_user(role: :superuser)
    session = user |> signed_in!() |> stepped_up!()

    resp = sreq(session, :delete, "/api/users/#{user.id}")
    assert resp.status == 422
    assert error_code(resp) == "invalid"

    assert Enum.any?(entries(resp), fn entry ->
             entry["code"] == "not_allowed" and entry["path"] == "id"
           end)

    stored = reload_user(user)
    assert stored.scheduled_deletion == nil
    assert stored.disabled == false
  end

  @tag story: "PROFILE-13", story_line: "cross:auth.missing_grant"
  test "PROFILE-13 cross:auth.missing_grant a personal access token can't delete the account" do
    user = confirmed_user()

    resp = bearer(pat(user), :delete, "/api/users/#{user.id}")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"

    stored = reload_user(user)
    assert stored.scheduled_deletion == nil
    assert stored.disabled == false
  end
end
