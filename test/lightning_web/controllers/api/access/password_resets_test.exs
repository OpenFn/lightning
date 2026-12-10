defmodule LightningWeb.API.Access.PasswordResetsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  @new_password "a brand new long password"

  defp json_conn,
    do:
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

  defp reset_token(user) do
    {token, user_token} =
      UserToken.build_email_token(user, "reset_password", user.email)

    Repo.insert!(user_token)
    token
  end

  describe "requesting a reset" do
    test "emails a link to the app's reset page and answers 202 with no body" do
      user = insert(:user)

      conn = post(json_conn(), ~p"/api/password_resets", %{email: user.email})

      assert conn.status == 202
      assert conn.resp_body == ""

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == user.email

        assert email.text_body =~
                 LightningWeb.Endpoint.url() <> "/users/reset_password/"
      end)
    end

    test "answers the same 202 for an email no account has, and sends nothing" do
      conn =
        post(json_conn(), ~p"/api/password_resets", %{
          email: "nobody@example.com"
        })

      assert conn.status == 202
      assert conn.resp_body == ""
      assert_no_email_sent()
    end

    test "reports a missing email and any other key together" do
      json_conn()
      |> post(~p"/api/password_resets", %{name: "Ada"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/email",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "resetting the password" do
    test "sets it, signs the person out everywhere, revokes their access tokens, and signs no one in" do
      user = insert(:user)
      api_token = Accounts.generate_api_token(user)
      session = session_conn(build_conn(), user)
      token = reset_token(user)

      conn =
        put(json_conn(), ~p"/api/password_resets/#{token}", %{
          password: @new_password
        })

      assert conn.status == 204
      assert conn.resp_body == ""
      assert conn.resp_cookies == %{}

      assert Accounts.get_user_by_email_and_password(user.email, @new_password)
      assert Repo.all(UserToken.user_and_contexts_query(user, :all)) == []

      session
      |> get(~p"/api/session")
      |> assert_problem(401, :unauthenticated, [])

      json_conn()
      |> put_req_header("authorization", "Bearer " <> api_token)
      |> get(~p"/api/v3/me")
      |> assert_problem(401, :invalid_token, [])
    end

    test "answers not found for an unknown token, or one already used" do
      user = insert(:user)
      token = reset_token(user)
      body = %{password: @new_password}

      assert json_conn()
             |> put(~p"/api/password_resets/#{token}", body)
             |> Map.get(:status) == 204

      for token <- [token, "not-a-token"] do
        json_conn()
        |> put(~p"/api/password_resets/#{token}", body)
        |> assert_problem(404, :not_found, [])
      end
    end

    test "refuses a password that is too short, and keeps the link working" do
      user = insert(:user)
      token = reset_token(user)

      json_conn()
      |> put(~p"/api/password_resets/#{token}", %{password: "short"})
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
