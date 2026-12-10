Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile06Test do
  @moduledoc """
  PROFILE-06: User can regenerate their MFA backup codes.

  Spec: `POST /api/me/mfa/backup_codes` with a session token stepped up.
  Replaces every backup code; the old ones stop working at once. Answers 201
  with the settings. Without a step-up, 403 `step_up_required`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-06", story_line: "story"
  test "PROFILE-06 story a user regenerates their MFA backup codes" do
    %{user: user, secret: secret, codes: old_codes} = mfa_user()

    session = user |> signed_in!(secret: secret) |> stepped_up!()

    resp = sreq(session, :post, "/api/me/mfa/backup_codes")
    assert resp.status == 201
    assert data(resp)["enabled"] == true

    new_codes =
      data(resp)["backup_codes"] |> Enum.map(& &1["code"]) |> Enum.sort()

    assert length(new_codes) == 10
    assert MapSet.disjoint?(MapSet.new(new_codes), MapSet.new(old_codes))
    assert backup_code_values(user) == new_codes
  end

  @tag story: "PROFILE-06", story_line: "req:1"
  test "PROFILE-06 req:1 old codes stop working" do
    %{user: user, secret: secret, codes: [old_code | _]} = mfa_user()

    session = user |> signed_in!(secret: secret) |> stepped_up!()

    resp = sreq(session, :post, "/api/me/mfa/backup_codes")
    assert resp.status == 201
    [new_code | _] = data(resp)["backup_codes"] |> Enum.map(& &1["code"])

    {with_old, old_session} = sign_in(user, backup_code: old_code)
    assert with_old.status == 401
    assert sreq(old_session, :get, "/api/me").status == 401

    {with_new, new_session} = sign_in(user, backup_code: new_code)
    assert with_new.status == 201
    assert sreq(new_session, :get, "/api/me").status == 200
  end

  @tag story: "PROFILE-06", story_line: "scen:auth.sudo_expired"
  test "PROFILE-06 scen:auth.sudo_expired must re-enter their password or an MFA code first" do
    %{user: user, secret: secret, codes: codes} = mfa_user()

    session = signed_in!(user, secret: secret)
    age_tokens(user)

    resp = sreq(session, :post, "/api/me/mfa/backup_codes")
    assert resp.status == 403
    assert error_code(resp) == "step_up_required"
    assert backup_code_values(user) == Enum.sort(codes)
  end

  @tag story: "PROFILE-06", story_line: "cross:auth.missing_grant"
  test "PROFILE-06 cross:auth.missing_grant a personal access token can't regenerate backup codes" do
    %{user: user, codes: codes} = mfa_user()

    resp = bearer(pat(user), :post, "/api/me/mfa/backup_codes")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert backup_code_values(user) == Enum.sort(codes)
  end
end
