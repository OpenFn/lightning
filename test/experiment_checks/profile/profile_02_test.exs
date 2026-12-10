Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile02Test do
  @moduledoc """
  PROFILE-02: User can change their email address.

  Spec: `PATCH /api/users/:id` with `email`, on your own id, with a session
  token stepped up. The address isn't changed until the person follows the
  link sent to the new address; until then it is `pending_email` on
  `GET /api/me`. The link is confirmed with `PUT /api/confirmations/:token`,
  which answers `{"data": {"confirmed": "email"}}`. A personal access token
  sending `email` answers 403 `forbidden`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  defp request_change(user, new_email) do
    session = user |> signed_in!() |> stepped_up!()
    # Drop anything delivered before the change (sign-in notices and so on).
    _ = delivered_emails()

    {resp, session} =
      session_call(
        session,
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "email" => new_email
        })
      )

    {resp, session}
  end

  @tag story: "PROFILE-02", story_line: "story"
  test "PROFILE-02 story a user changes their email address and confirms it" do
    user = confirmed_user()
    new_email = "changed-#{System.unique_integer([:positive])}@example.com"

    {resp, session} = request_change(user, new_email)
    assert resp.status == 200

    emails = delivered_emails()

    assert Enum.any?(emails, fn email ->
             Enum.any?(email.to, fn {_, address} -> address == new_email end)
           end),
           "no email was sent to the new address"

    confirmed = confirm_from_emails(session, emails)
    assert confirmed, "no link in the emails could be confirmed"
    assert confirmed.status == 200
    assert data(confirmed) == %{"confirmed" => "email"}

    assert reload_user(user).email == new_email

    me = sreq(session, :get, "/api/me")
    assert me.status == 200
    assert user_field(me, "email") == new_email
  end

  @tag story: "PROFILE-02", story_line: "req:1"
  test "PROFILE-02 req:1 change takes effect only after confirming the new address" do
    user = confirmed_user()
    old_email = user.email
    new_email = "pending-#{System.unique_integer([:positive])}@example.com"

    {resp, session} = request_change(user, new_email)
    assert resp.status == 200
    assert user_field(resp, "email") == old_email

    assert reload_user(user).email == old_email

    me = sreq(session, :get, "/api/me")
    assert me.status == 200
    assert user_field(me, "email") == old_email
    assert user_field(me, "pending_email") == new_email

    # The old address still signs in; the new one doesn't yet.
    {old_sign_in, _} = sign_in(%{user | email: old_email})
    assert old_sign_in.status == 201

    {new_sign_in, _} = sign_in(%{user | email: new_email})
    assert new_sign_in.status == 401
  end

  @tag story: "PROFILE-02", story_line: "cross:auth.missing_grant"
  test "PROFILE-02 cross:auth.missing_grant a personal access token can't change the email" do
    user = confirmed_user()
    old_email = user.email

    resp =
      bearer(
        pat(user),
        :patch,
        "/api/users/#{user.id}",
        user_body(user, %{
          "email" => "nope-#{System.unique_integer([:positive])}@example.com"
        })
      )

    assert resp.status == 403
    assert error_code(resp) == "forbidden"
    assert reload_user(user).email == old_email
  end
end
