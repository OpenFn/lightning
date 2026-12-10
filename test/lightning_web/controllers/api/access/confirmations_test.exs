defmodule LightningWeb.API.Access.ConfirmationsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.UserToken
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Repo

  defp json_conn,
    do:
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

  defp email_token(user, context, sent_to) do
    {token, user_token} = UserToken.build_email_token(user, context, sent_to)
    Repo.insert!(user_token)
    token
  end

  defp confirmation_token(user), do: email_token(user, "confirm", user.email)

  # An account past the grace period on an instance that requires confirmed
  # email addresses.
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

  describe "resending by email" do
    test "sends the confirmation email and answers 202 with no body" do
      user = insert(:user, confirmed_at: nil)

      conn = post(json_conn(), ~p"/api/confirmations", %{email: user.email})

      assert {conn.status, conn.resp_body} == {202, ""}
      assert_email_sent(subject: "Confirm your OpenFn account")
    end

    test "answers the same 202 for an unknown or confirmed account, and sends nothing" do
      confirmed = insert(:user, confirmed_at: DateTime.utc_now())

      for email <- ["nobody@example.com", confirmed.email] do
        conn = post(json_conn(), ~p"/api/confirmations", %{email: email})
        assert {conn.status, conn.resp_body} == {202, ""}
      end

      assert_no_email_sent()
    end

    test "without a session needs an email" do
      json_conn()
      |> post(~p"/api/confirmations", %{})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "resending while signed in" do
    test "sends to the person, three times in a window, then answers too many requests" do
      user = insert(:user, confirmed_at: nil)
      conn = session_conn(build_conn(), user)

      for _try <- 1..3 do
        answer = post(conn, ~p"/api/confirmations", "")
        assert {answer.status, answer.resp_body} == {202, ""}
      end

      conn
      |> post(~p"/api/confirmations", "")
      |> assert_problem(429, :too_many_requests, [])
    end

    test "works for an account shut out until it confirms" do
      user = locked_out_user()

      answer =
        build_conn() |> session_conn(user) |> post(~p"/api/confirmations", "")

      assert answer.status == 202
      assert_email_sent(subject: "Confirm your OpenFn account")
    end

    test "needs the session's CSRF token" do
      user = insert(:user, confirmed_at: nil)

      build_conn()
      |> session_conn(user, csrf: false)
      |> post(~p"/api/confirmations", "")
      |> assert_problem(400, :invalid_header, [
        %{
          "header" => "x-csrf-token",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert_no_email_sent()
    end
  end

  describe "confirming" do
    test "an account shut out until it confirms lets the person back in" do
      user = locked_out_user()
      token = confirmation_token(user)
      conn = session_conn(build_conn(), user)

      conn
      |> get(~p"/api/v3/me")
      |> assert_problem(401, :unauthenticated, [])

      answer = put(conn, ~p"/api/confirmations/#{token}", "")

      assert json_response(answer, 200) == %{
               "data" => %{"confirmed" => "account"}
             }

      assert Accounts.get_user!(user.id).confirmed_at
      assert conn |> get(~p"/api/v3/me") |> json_response(200)
    end

    test "a new email address replaces the old one" do
      user = insert(:user)
      token = email_token(user, "change:#{user.email}", "new@example.com")

      answer =
        build_conn()
        |> session_conn(user)
        |> put(~p"/api/confirmations/#{token}", "")

      assert json_response(answer, 200) == %{
               "data" => %{"confirmed" => "email"}
             }

      assert Accounts.get_user!(user.id).email == "new@example.com"
    end

    test "a credential transfer moves the credential to its recipient" do
      owner = insert(:user)
      receiver = insert(:user)
      credential = insert(:credential, user_id: owner.id)

      :ok =
        Lightning.Credentials.initiate_credential_transfer(
          owner,
          receiver,
          credential
        )

      [token] =
        receive do
          {:email, email} ->
            Regex.run(~r{/transfer/([^\s/]+)}, email.text_body,
              capture: :all_but_first
            )
        end

      answer =
        build_conn()
        |> session_conn(owner)
        |> put(~p"/api/confirmations/#{token}", "")

      assert json_response(answer, 200) == %{
               "data" => %{"confirmed" => "credential_transfer"}
             }

      assert Repo.get!(Lightning.Credentials.Credential, credential.id).user_id ==
               receiver.id
    end

    test "answers not found for a token that is unknown, used, or sent to someone else" do
      user = insert(:user, confirmed_at: nil)
      someone_else = insert(:user, confirmed_at: nil)
      theirs = confirmation_token(someone_else)
      used = confirmation_token(user)
      conn = session_conn(build_conn(), user)

      assert conn
             |> put(~p"/api/confirmations/#{used}", "")
             |> json_response(200)

      for token <- ["not-a-token", used, theirs] do
        conn
        |> put(~p"/api/confirmations/#{token}", "")
        |> assert_problem(404, :not_found, [])
      end

      refute Accounts.get_user!(someone_else.id).confirmed_at
    end

    test "only confirms the account while the person is shut out" do
      user = locked_out_user()
      token = email_token(user, "change:#{user.email}", "new@example.com")

      build_conn()
      |> session_conn(user)
      |> put(~p"/api/confirmations/#{token}", "")
      |> assert_problem(404, :not_found, [])

      assert Accounts.get_user!(user.id).email == user.email
    end

    test "needs a session" do
      user = insert(:user, confirmed_at: nil)
      token = confirmation_token(user)

      conn =
        build_conn()
        |> from_own_page()
        |> put(~p"/api/confirmations/#{token}", "")

      assert_problem(conn, 401, :unauthenticated, [])

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Session realm="Lightning")
             ]

      refute Accounts.get_user!(user.id).confirmed_at
    end
  end
end
