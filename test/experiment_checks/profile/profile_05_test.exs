Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile05Test do
  @moduledoc """
  PROFILE-05: User can view their MFA backup codes.

  Spec: `GET /api/me/mfa` with a session token. Backup codes need it stepped
  up: without a stepped-up session, `backup_codes` is `null`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @tag story: "PROFILE-05", story_line: "story"
  test "PROFILE-05 story a user views their MFA backup codes" do
    %{user: user, secret: secret, codes: codes} = mfa_user()

    session = user |> signed_in!(secret: secret) |> stepped_up!()

    resp = sreq(session, :get, "/api/me/mfa")
    assert resp.status == 200
    assert data(resp)["enabled"] == true

    shown = data(resp)["backup_codes"]
    assert is_list(shown)
    assert shown |> Enum.map(& &1["code"]) |> Enum.sort() == Enum.sort(codes)
    assert Enum.all?(shown, &Map.has_key?(&1, "used_at"))
  end

  @tag story: "PROFILE-05", story_line: "scen:auth.sudo_expired"
  test "PROFILE-05 scen:auth.sudo_expired must re-enter their password or an MFA code first" do
    %{user: user, secret: secret} = mfa_user()

    session = signed_in!(user, secret: secret)
    age_tokens(user)

    resp = sreq(session, :get, "/api/me/mfa")
    assert resp.status == 200
    assert data(resp)["enabled"] == true
    assert data(resp)["backup_codes"] == nil

    session = stepped_up!(session)

    resp = sreq(session, :get, "/api/me/mfa")
    assert resp.status == 200
    assert is_list(data(resp)["backup_codes"])
  end

  @tag story: "PROFILE-05", story_line: "cross:auth.missing_grant"
  test "PROFILE-05 cross:auth.missing_grant a personal access token can't read backup codes" do
    %{user: user} = mfa_user()

    resp = bearer(pat(user), :get, "/api/me/mfa")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"
  end
end
