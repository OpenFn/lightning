Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile08Test do
  @moduledoc """
  PROFILE-08: User can create a personal access token.

  Spec: `POST /api/me/tokens` with a session token stepped up, no body.
  Answers 201 with the token entry, where `token` is the whole token. It is
  never shown again: `GET /api/me/tokens` masks it.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers
  import Ecto.Query, only: [from: 2]

  @tag story: "PROFILE-08", story_line: "story"
  test "PROFILE-08 story a user creates a personal access token" do
    user = confirmed_user()
    session = user |> signed_in!() |> stepped_up!()

    resp = sreq(session, :post, "/api/me/tokens")
    assert resp.status == 201

    entry = data(resp)
    assert is_binary(entry["id"])
    assert is_binary(entry["token"])
    assert Map.has_key?(entry, "inserted_at")

    me = bearer(entry["token"], :get, "/api/me")
    assert me.status == 200
    assert data(me)["id"] == user.id
  end

  @tag story: "PROFILE-08", story_line: "req:1"
  test "PROFILE-08 req:1 token value is shown only once" do
    user = confirmed_user()
    session = user |> signed_in!() |> stepped_up!()

    created = sreq(session, :post, "/api/me/tokens")
    assert created.status == 201
    %{"id" => id, "token" => whole} = data(created)

    list = sreq(session, :get, "/api/me/tokens")
    assert list.status == 200

    entry = Enum.find(data(list), &(&1["id"] == id))
    assert entry, "the new token isn't listed"
    assert is_binary(entry["token"])
    refute entry["token"] == whole
    refute String.contains?(list.resp_body, whole)

    # Listing with the token itself doesn't reveal it either.
    by_token = bearer(whole, :get, "/api/me/tokens")
    assert by_token.status == 200
    refute String.contains?(by_token.resp_body, whole)
  end

  @tag story: "PROFILE-08", story_line: "cross:auth.missing_grant"
  test "PROFILE-08 cross:auth.missing_grant a personal access token can't create another" do
    user = confirmed_user()
    token = pat(user)

    count = fn ->
      Lightning.Repo.aggregate(
        from(t in Lightning.Accounts.UserToken,
          where: t.user_id == ^user.id and t.context == "api"
        ),
        :count
      )
    end

    before = count.()

    resp = bearer(token, :post, "/api/me/tokens")
    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert count.() == before
  end
end
