defmodule LightningWeb.API.Access.ConfirmingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.UserToken
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Repo

  @session_challenge [~s(Session realm="Lightning")]

  defp email_token(user, context, sent_to) do
    {encoded, user_token} = UserToken.build_email_token(user, context, sent_to)
    Repo.insert!(user_token)
    encoded
  end

  defp confirm(conn, token), do: put(conn, ~p"/api/confirmations/#{token}")

  defp resend(conn, body \\ nil) do
    if body,
      do: post(conn, ~p"/api/confirmations", Jason.encode!(body)),
      else: post(conn, ~p"/api/confirmations")
  end

  defp locked_out_user do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn
      :require_email_verification -> true
      flag -> ConfigAPI.check_flag?(flag)
    end)

    insert(:user,
      confirmed_at: nil,
      inserted_at: DateTime.add(DateTime.utc_now(), -49, :hour)
    )
  end

  describe "confirming" do
    test "an account confirms it, once" do
      user = insert(:user, confirmed_at: nil)
      token = email_token(user, "confirm", user.email)
      conn = session_conn(build_conn(), user)

      assert conn |> confirm(token) |> json_response(200) == %{
               "data" => %{"confirmed" => "account"}
             }

      assert Repo.reload!(user).confirmed_at

      conn |> confirm(token) |> assert_problem(404, :not_found, [])
    end

    test "a new email address replaces the old one" do
      user = insert(:user)
      token = email_token(user, "change:#{user.email}", "new@example.com")

      assert build_conn()
             |> session_conn(user)
             |> confirm(token)
             |> json_response(200) == %{"data" => %{"confirmed" => "email"}}

      assert Repo.reload!(user).email == "new@example.com"
    end

    test "works for an account shut out until it confirms" do
      user = locked_out_user()
      token = email_token(user, "confirm", user.email)

      assert build_conn()
             |> session_conn(user)
             |> confirm(token)
             |> json_response(200) == %{"data" => %{"confirmed" => "account"}}

      refute Accounts.locked_out?(Repo.reload!(user))
    end

    test "a token sent to someone else, or unknown, is not found" do
      owner = insert(:user, confirmed_at: nil)
      token = email_token(owner, "confirm", owner.email)
      conn = session_conn(build_conn(), insert(:user))

      for token <- [token, "not-a-token"] do
        conn |> confirm(token) |> assert_problem(404, :not_found, [])
      end

      refute Repo.reload!(owner).confirmed_at
    end

    test "needs a session" do
      build_conn()
      |> from_own_page()
      |> confirm("anything")
      |> assert_unauthenticated(:unauthenticated, @session_challenge)
    end

    test "needs the session's CSRF token" do
      user = insert(:user, confirmed_at: nil)
      token = email_token(user, "confirm", user.email)

      build_conn()
      |> session_conn(user, csrf: false)
      |> confirm(token)
      |> assert_problem(400, :invalid_header, [
        %{
          "header" => "x-csrf-token",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "an account not yet confirmed" do
    test "past the grace period is shut out of every other route" do
      user = locked_out_user()

      build_conn()
      |> session_conn(user)
      |> get(~p"/api/v3/me")
      |> assert_unauthenticated(:unauthenticated, ["Bearer"])
    end
  end

  describe "resending the confirmation email" do
    test "signed in, sends it to the person, three times in 15 minutes" do
      user = insert(:user, confirmed_at: nil)
      conn = session_conn(build_conn(), user)

      for _ <- 1..3 do
        assert conn |> resend() |> response(202) == ""
        assert_email_sent(to: user.email)
      end

      conn |> resend() |> assert_problem(429, :too_many_requests, [])
      refute_email_sent()
    end

    test "signed in and already confirmed, sends nothing" do
      user = insert(:user, confirmed_at: DateTime.utc_now(:second))
      conn = session_conn(build_conn(), user)

      assert conn |> resend() |> response(202) == ""
      refute_email_sent()
    end

    test "works for an account shut out until it confirms" do
      user = locked_out_user()

      assert build_conn() |> session_conn(user) |> resend() |> response(202) ==
               ""

      assert_email_sent(to: user.email)
    end

    test "by email answers alike whether or not an account has it" do
      user = insert(:user, confirmed_at: nil)

      for email <- [user.email, "nobody@example.com"] do
        assert build_conn()
               |> from_own_page()
               |> resend(%{email: email})
               |> response(202) == ""
      end

      assert_email_sent(to: Swoosh.Email.Recipient.format(user))
      refute_email_sent()
    end

    test "by email needs the email, and nothing else" do
      build_conn()
      |> from_own_page()
      |> resend(%{"emial" => "ada@example.com"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/emial",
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
end
