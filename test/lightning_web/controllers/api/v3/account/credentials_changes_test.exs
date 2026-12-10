defmodule LightningWeb.API.V3.Account.CredentialsChangesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  defp doc(id, attributes),
    do: %{"data" => %{"type" => "users", "id" => id, "attributes" => attributes}}

  defp patch_self(conn, user, attributes),
    do: patch(conn, ~p"/api/v3/users/#{user.id}", doc(user.id, attributes))

  defp token_conn(user) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header(
      "authorization",
      "Bearer " <> Accounts.generate_api_token(user)
    )
  end

  defp change_token(user) do
    context = "change:#{user.email}"

    {encoded, user_token} =
      UserToken.build_email_token(user, context, "new@example.com")

    Repo.insert!(user_token)
    encoded
  end

  describe "changing your email" do
    test "on a stepped-up session, sends a link and changes nothing until it is confirmed" do
      user = insert(:user)
      conn = session_conn(build_conn(), user, access_confirmed: true)

      body =
        conn
        |> patch_self(user, %{"email" => "new@example.com"})
        |> json_response(200)

      assert body["data"]["attributes"]["email"] == user.email
      assert body["data"]["attributes"]["pending_email"] == "new@example.com"
      assert Repo.reload!(user).email == user.email
      # The old address is told, then the link goes to the new one.
      assert_email_sent(fn email ->
        match?([{_, old}] when old == user.email, email.to)
      end)

      assert_email_sent(fn email ->
        match?([{_, "new@example.com"}], email.to)
      end)
    end

    test "confirming the link replaces the address" do
      user = insert(:user)
      token = change_token(user)

      body =
        build_conn()
        |> session_conn(user)
        |> put(~p"/api/v3/confirmations/#{token}")
        |> json_response(200)

      assert body == %{
               "data" => %{
                 "type" => "confirmations",
                 "attributes" => %{"confirmed" => "email"}
               }
             }

      assert Repo.reload!(user).email == "new@example.com"
    end

    test "a used, unknown or someone else's link is 404" do
      user = insert(:user)
      other = insert(:user)
      others_token = change_token(other)

      for token <- [others_token, "not-a-token"] do
        conn =
          build_conn()
          |> session_conn(user)
          |> put(~p"/api/v3/confirmations/#{token}")

        assert_problem(conn, 404, :not_found, [])
      end

      assert Repo.reload!(other).email == other.email
    end

    test "needs a session that has stepped up, and a session token" do
      user = insert(:user)

      conn =
        build_conn()
        |> session_conn(user)
        |> patch_self(user, %{"email" => "new@example.com"})

      assert_problem(conn, 403, :step_up_required, [])

      conn =
        user |> token_conn() |> patch_self(user, %{"email" => "new@example.com"})

      assert_problem(conn, 403, :forbidden, [])
      assert Accounts.pending_email(user) == nil
    end

    test "your own address is unchanged, and another person's is taken" do
      user = insert(:user)
      other = insert(:user)

      for {email, code, detail} <- [
            {user.email, "unchanged", "did not change"},
            {other.email, "taken", "has already been taken"}
          ] do
        conn =
          build_conn()
          |> session_conn(user, access_confirmed: true)
          |> patch_self(user, %{"email" => email})

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/data/attributes/email",
            "code" => code,
            "detail" => detail
          }
        ])
      end
    end
  end

  describe "correcting the address from the confirmation screen" do
    test "sends the link to the corrected address, three times in 15 minutes, then 429" do
      user = insert(:user, confirmed_at: nil)

      for n <- 1..4 do
        conn =
          build_conn()
          |> session_conn(user)
          |> post(~p"/api/v3/email_corrections", %{
            "data" => %{
              "type" => "email-corrections",
              "attributes" => %{"email" => "fixed#{n}@example.com"}
            }
          })

        if n <= 3,
          do: assert(response(conn, 202) == ""),
          else: assert_problem(conn, 429, :too_many_requests, [])
      end

      assert Repo.reload!(user).email == user.email
    end

    test "is refused to an account already confirmed" do
      user = insert(:user, confirmed_at: DateTime.utc_now())

      conn =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/v3/email_corrections", %{
          "data" => %{
            "type" => "email-corrections",
            "attributes" => %{"email" => "fixed@example.com"}
          }
        })

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "changing your password" do
    test "needs the current password, ends other sessions and tokens, and keeps this one" do
      user = insert(:user)
      other_session = Accounts.generate_user_session_token(user)
      pat = Accounts.generate_api_token(user)
      conn = session_conn(build_conn(), user, access_confirmed: true)

      conn =
        patch_self(conn, user, %{
          "password" => "a brand new password",
          "current_password" => "hello world!"
        })

      assert json_response(conn, 200)["data"]["id"] == user.id

      refute Accounts.get_user_by_session_token(other_session)
      refute Accounts.get_user_by_api_token(pat)

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "a brand new password"
             )

      # The session that changed it still works.
      kept = get_session(conn, :user_token)
      assert Accounts.get_user_by_session_token(kept).id == user.id
    end

    test "a wrong or missing current password is one 422, and changes nothing" do
      user = insert(:user)

      for {attrs, code, detail} <- [
            {%{"current_password" => "wrong"}, "mismatch", "is not valid"},
            {%{}, "required", "can't be blank"}
          ] do
        conn =
          build_conn()
          |> session_conn(user, access_confirmed: true)
          |> patch_self(user, Map.put(attrs, "password", "a brand new password"))

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/data/attributes/current_password",
            "code" => code,
            "detail" => detail
          }
        ])
      end

      assert Accounts.get_user_by_email_and_password(user.email, "hello world!")
    end

    test "needs a stepped-up session token" do
      user = insert(:user)

      attrs = %{
        "password" => "a brand new password",
        "current_password" => "hello world!"
      }

      conn = build_conn() |> session_conn(user) |> patch_self(user, attrs)
      assert_problem(conn, 403, :step_up_required, [])

      conn = user |> token_conn() |> patch_self(user, attrs)
      assert_problem(conn, 403, :forbidden, [])

      assert Accounts.get_user_by_email_and_password(user.email, "hello world!")
    end
  end
end
