defmodule LightningWeb.API.Access.ResettingPasswordTest do
  @moduledoc "ACCESS-06: resetting a forgotten password."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  @new_password "a brand new password"

  defp reset_token(user) do
    {token, user_token} =
      UserToken.build_email_token(user, "reset_password", user.email)

    Repo.insert!(user_token)
    token
  end

  defp request_reset(email),
    do:
      build_conn()
      |> from_own_page()
      |> post(~p"/api/password_resets", Jason.encode!(%{email: email}))

  defp reset(token, body),
    do:
      build_conn()
      |> from_own_page()
      |> put(~p"/api/password_resets/#{token}", Jason.encode!(body))

  describe "requesting a reset" do
    test "emails a link to the account, and answers 202 whether or not it exists" do
      user = insert(:user)

      assert request_reset(user.email) |> response(202) == ""

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == user.email
        assert email.text_body =~ "/users/reset_password/"
      end)

      assert request_reset("nobody@example.com") |> response(202) == ""
      refute_email_sent()
    end

    test "sends nothing to an account that may not sign in" do
      user = insert(:user, scheduled_deletion: DateTime.utc_now())

      assert request_reset(user.email) |> response(202) == ""
      refute_email_sent()
    end

    test "a body that isn't an object is malformed" do
      build_conn()
      |> from_own_page()
      |> post(~p"/api/password_resets", "[1]")
      |> assert_problem(400, :malformed, [])
    end
  end

  describe "resetting with the emailed link" do
    test "sets the password, revokes every session and personal access token, and doesn't sign in" do
      user = insert(:user)
      api_token = Accounts.generate_api_token(user)
      session = session_conn(build_conn(), user)
      token = reset_token(user)

      conn = reset(token, %{password: @new_password})
      assert response(conn, 204) == ""
      assert get_resp_header(conn, "set-cookie") == []

      assert Accounts.get_user_by_email_and_password(user.email, @new_password)

      session |> get(~p"/api/session") |> assert_session_refused()
      refute Accounts.get_user_by_api_token(api_token)

      # The link works once.
      token
      |> reset(%{password: "yet another password"})
      |> assert_problem(404, :not_found)
    end

    test "an unknown token is not found" do
      "not-a-token"
      |> reset(%{password: @new_password})
      |> assert_problem(404, :not_found)
    end

    test "refuses a password that isn't valid, and any other key, and keeps the link" do
      user = insert(:user)
      token = reset_token(user)

      body =
        token
        |> reset(%{password: "short", other: 1})
        |> assert_problem(422, :invalid)

      assert body["errors"]
             |> Enum.map(&{&1["pointer"], &1["code"]})
             |> Enum.sort() ==
               [{"#/other", "unknown_key"}, {"#/password", "too_short"}]

      token |> reset(%{password: "short"}) |> assert_problem(422, :invalid)
      assert token |> reset(%{password: @new_password}) |> response(204)
    end
  end
end
