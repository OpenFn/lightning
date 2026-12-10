Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile09Test do
  @moduledoc """
  PROFILE-09: User can delete a personal access token.

  Spec: `DELETE /api/me/tokens/:id` with a personal access token or a session
  token. Revokes the token straight away, on every route. Answers 204 with no
  body. The token's `id` comes from `GET /api/me/tokens`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers
  import Ecto.Query, only: [from: 2]

  # Finds the id of `token` the way a client would: create it through the API
  # is session-only, so the token here is seeded, and its id is read from the
  # stored row (the list masks the value).
  defp token_id(token) do
    Lightning.Repo.one!(
      from(t in Lightning.Accounts.UserToken,
        where: t.token == ^token and t.context == "api",
        select: t.id
      )
    )
  end

  @tag story: "PROFILE-09", story_line: "story"
  test "PROFILE-09 story a user deletes a personal access token" do
    user = confirmed_user()
    keeper = pat(user)
    doomed = pat(user)
    doomed_id = token_id(doomed)

    listed = bearer(keeper, :get, "/api/me/tokens")
    assert listed.status == 200
    assert Enum.any?(data(listed), &(&1["id"] == doomed_id))

    resp = bearer(keeper, :delete, "/api/me/tokens/#{doomed_id}")
    assert resp.status == 204
    assert resp.resp_body == ""

    listed = bearer(keeper, :get, "/api/me/tokens")
    assert listed.status == 200
    refute Enum.any?(data(listed), &(&1["id"] == doomed_id))
  end

  @tag story: "PROFILE-09", story_line: "req:1"
  test "PROFILE-09 req:1 deleted token stops working immediately" do
    user = confirmed_user()
    session = signed_in!(user)
    doomed = pat(user)

    assert bearer(doomed, :get, "/api/me").status == 200

    resp = sreq(session, :delete, "/api/me/tokens/#{token_id(doomed)}")
    assert resp.status == 204

    assert bearer(doomed, :get, "/api/me").status == 401
    assert bearer(doomed, :get, "/api/me/tokens").status == 401
    assert bearer(doomed, :get, "/api/projects").status == 401
  end

  @tag story: "PROFILE-09", story_line: "cross:auth.missing_grant"
  test "PROFILE-09 cross:auth.missing_grant a token without the grant can't delete tokens" do
    user = confirmed_user()
    doomed = pat(user)

    resp = bearer(sync_token(), :delete, "/api/me/tokens/#{token_id(doomed)}")
    assert resp.status == 403
    assert error_code(resp) == "insufficient_scope"

    assert bearer(doomed, :get, "/api/me").status == 200
  end
end
