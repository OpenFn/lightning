defmodule LightningWeb.API.Me.EmailTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts

  setup do
    %{user: insert(:user, email: "ada@example.com")}
  end

  describe "changing your email" do
    test "waits for the new address to be confirmed, and tells the old one",
         %{conn: conn, user: user} do
      conn = session_conn(conn, user, access_confirmed: true)

      body =
        conn
        |> patch(~p"/api/users/#{user.id}", %{email: "grace@example.com"})
        |> json_response(200)

      assert body["data"]["attributes"]["email"] == "ada@example.com"
      assert Accounts.get_user!(user.id).email == "ada@example.com"
      assert Accounts.pending_email(user) == "grace@example.com"

      assert_email_sent(fn email ->
        assert [{_, "ada@example.com"}] = email.to
      end)

      assert_email_sent(fn email ->
        assert [{_, "grace@example.com"}] = email.to
      end)

      assert %{
               "data" => %{
                 "attributes" => %{"pending_email" => "grace@example.com"}
               }
             } =
               conn |> get(~p"/api/me") |> json_response(200)
    end

    test "following the link sent to the new address makes the change", %{
      user: user
    } do
      Accounts.request_email_update(user, "grace@example.com")

      token =
        receive do
          {:email, %{to: [{_, "grace@example.com"}], text_body: text}} ->
            [_, token] = Regex.run(~r{confirm_email/([^\s"]+)}, text)
            token
        end

      assert {:ok, %{email: "grace@example.com"}} =
               Accounts.update_user_email(user, token)
    end

    test "needs a stepped-up session", %{conn: conn, user: user} do
      conn
      |> session_conn(user)
      |> patch(~p"/api/users/#{user.id}", %{email: "grace@example.com"})
      |> assert_problem(403, :step_up_required, [])

      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(user)
      |> patch(~p"/api/users/#{user.id}", %{email: "grace@example.com"})
      |> assert_problem(403, :forbidden, [])

      assert Accounts.pending_email(user) == nil
    end

    test "refuses the address you have and one someone else holds", %{
      conn: conn,
      user: user
    } do
      insert(:user, email: "taken@example.com")
      conn = session_conn(conn, user, access_confirmed: true)

      for {email, code, detail} <- [
            {"ada@example.com", "unchanged", "did not change"},
            {"taken@example.com", "taken", "has already been taken"}
          ] do
        conn
        |> patch(~p"/api/users/#{user.id}", %{email: email})
        |> assert_problem(422, :invalid, [
          %{"pointer" => "#/email", "code" => code, "detail" => detail}
        ])
      end
    end
  end

  describe "correcting the address of an unconfirmed account" do
    setup do
      %{user: insert(:user, email: "lin@exmaple.com", confirmed_at: nil)}
    end

    test "sends the confirmation to the corrected address", %{
      conn: conn,
      user: user
    } do
      conn
      |> session_conn(user)
      |> post(~p"/api/confirmations", %{email: "lin@example.com"})
      |> response(202)

      assert Accounts.pending_email(user) == "lin@example.com"
    end

    test "is rate limited", %{conn: conn, user: user} do
      conn = session_conn(conn, user)

      for n <- 1..3 do
        conn
        |> post(~p"/api/confirmations", %{email: "lin#{n}@example.com"})
        |> response(202)
      end

      conn = post(conn, ~p"/api/confirmations", %{email: "lin4@example.com"})
      assert_problem(conn, 429, :too_many_requests, [])
      assert get_resp_header(conn, "retry-after") == ["900"]
    end

    test "is refused to a confirmed account, which changes its email with a step-up",
         %{conn: conn} do
      user = insert(:user, confirmed_at: DateTime.utc_now())

      conn
      |> session_conn(user)
      |> post(~p"/api/confirmations", %{email: "new@example.com"})
      |> assert_problem(403, :forbidden, [])
    end
  end
end
