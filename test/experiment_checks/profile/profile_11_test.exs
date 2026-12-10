Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile11Test do
  @moduledoc """
  PROFILE-11: User can disconnect their GitHub account.

  Spec: `DELETE /api/me/github_connection` with a session token. Forgets the
  person's GitHub token and asks GitHub to revoke it. Answers 204 with no body,
  even if GitHub can't be reached.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  @github_token %{"access_token" => "gho_to_forget", "token_type" => "bearer"}

  setup do
    # Whatever the build asks GitHub, GitHub can't be reached here.
    Mox.stub(Lightning.Tesla.Mock, :call, fn _env, _opts ->
      {:error, :econnrefused}
    end)

    :ok
  end

  @tag story: "PROFILE-11", story_line: "story"
  test "PROFILE-11 story a user disconnects their GitHub account" do
    user = confirmed_user(github_oauth_token: @github_token)
    session = signed_in!(user)

    {resp, session} = session_call(session, :delete, "/api/me/github_connection")
    assert resp.status == 204
    assert resp.resp_body == ""

    assert reload_user(user).github_oauth_token == nil

    me = sreq(session, :get, "/api/me")
    assert me.status == 200
    assert github_connected(me) == false
  end

  @tag story: "PROFILE-11", story_line: "cross:auth.missing_grant"
  test "PROFILE-11 cross:auth.missing_grant a personal access token can't disconnect GitHub" do
    user = confirmed_user(github_oauth_token: @github_token)

    resp = bearer(pat(user), :delete, "/api/me/github_connection")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert reload_user(user).github_oauth_token == @github_token
  end
end
