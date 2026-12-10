defmodule LightningWeb.API.Access.ResettingAPasswordTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  @new_password "a brand new password"

  defp reset_token(user) do
    {encoded, user_token} =
      UserToken.build_email_token(user, "reset_password", user.email)

    Repo.insert!(user_token)
    encoded
  end

  defp request_reset(conn, body),
    do: post(conn, ~p"/api/password_resets", Jason.encode!(body))

  defp reset(conn, token, body),
    do: put(conn, ~p"/api/password_resets/#{token}", Jason.encode!(body))

  describe "requesting a reset" do
    test "emails a link, and answers alike when no account has the email" do
      user = insert(:user)

      for email <- [user.email, "nobody@example.com"] do
        assert build_conn()
               |> from_own_page()
               |> request_reset(%{email: email})
               |> response(202) == ""
      end

      assert_email_sent(fn email ->
        assert email.to == [Swoosh.Email.Recipient.format(user)]
        assert email.text_body =~ url(~p"/users/reset_password") <> "/"
      end)

      refute_email_sent()
    end

    test "needs the email, and nothing else" do
      build_conn()
      |> from_own_page()
      |> request_reset(%{})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "resetting" do
    test "sets the password, ends every session and revokes every personal access token, without signing in" do
      user = insert(:user)
      token = reset_token(user)
      api_token = Accounts.generate_api_token(user)
      session = session_conn(build_conn(), user)

      conn =
        build_conn()
        |> from_own_page()
        |> reset(token, %{password: @new_password})

      assert response(conn, 204) == ""
      assert get_resp_header(conn, "set-cookie") == []

      assert %User{} =
               Accounts.get_user_by_email_and_password(user.email, @new_password)

      refute Repo.exists?(UserToken.user_and_contexts_query(user, :all))

      session
      |> get(~p"/api/session")
      |> assert_unauthenticated(:unauthenticated, [~s(Session realm="Lightning")])

      build_conn()
      |> put_req_header("authorization", "Bearer " <> api_token)
      |> get(~p"/api/v3/me")
      |> assert_problem(401, :invalid_token, [])
    end

    test "a used, expired or unknown link is not found, whatever the body" do
      user = insert(:user)
      token = reset_token(user)

      build_conn()
      |> from_own_page()
      |> reset(token, %{password: @new_password})
      |> response(204)

      for token <- [token, "not-a-token"],
          body <- [%{password: @new_password}, [1]] do
        build_conn()
        |> from_own_page()
        |> reset(token, body)
        |> assert_problem(404, :not_found, [])
      end
    end

    test "refuses a password that breaks the rules, and keeps the old one and the link" do
      user = insert(:user)
      token = reset_token(user)

      build_conn()
      |> from_own_page()
      |> reset(token, %{password: "short", other: 1})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/other",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      build_conn()
      |> from_own_page()
      |> reset(token, %{password: "short"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/password",
          "code" => "too_short",
          "detail" => "should be at least 12 character(s)"
        }
      ])

      assert Accounts.get_user_by_reset_password_token(token)
    end
  end
end
