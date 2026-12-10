Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile07Test do
  @moduledoc """
  PROFILE-07: User can disable multi-factor authentication.

  Spec: `DELETE /api/me/mfa` with a session token stepped up. Answers 204 with
  no body.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-07", story_line: "story"
  test "PROFILE-07 story a user turns off multi-factor authentication" do
    %{user: user, secret: secret} = mfa_user()

    session = user |> signed_in!(secret: secret) |> stepped_up!()

    {resp, session} = session_call(session, :delete, "/api/me/mfa")
    assert resp.status == 204
    assert resp.resp_body == ""

    assert reload_user(user).mfa_enabled == false

    settings = sreq(session, :get, "/api/me/mfa")
    assert settings.status == 200
    assert data(settings)["enabled"] == false

    # Signing in no longer asks for a code.
    {plain, _} = sign_in(user)
    assert plain.status == 201
  end

  @tag story: "PROFILE-07", story_line: "cross:auth.missing_grant"
  test "PROFILE-07 cross:auth.missing_grant a personal access token can't turn off MFA" do
    %{user: user} = mfa_user()

    resp = bearer(pat(user), :delete, "/api/me/mfa")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert reload_user(user).mfa_enabled == true
  end
end
