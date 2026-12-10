defmodule LightningWeb.API.V3.Account.UpdatingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts

  defp doc(attributes), do: %{data: %{type: "users", attributes: attributes}}

  defp pat_conn(conn, user) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> assign_bearer(user)
  end

  describe "changing names" do
    test "with a session token", %{conn: conn} do
      user = insert(:user)

      body =
        conn
        |> session_conn(user)
        |> patch(~p"/api/v3/me", doc(%{first_name: "Ada", last_name: "Byron"}))
        |> json_response(200)

      assert %{"first_name" => "Ada", "last_name" => "Byron"} =
               body["data"]["attributes"]

      assert %{first_name: "Ada", last_name: "Byron"} =
               Accounts.get_user!(user.id)
    end

    test "with a personal access token", %{conn: conn} do
      user = insert(:user)

      conn
      |> pat_conn(user)
      |> patch(~p"/api/v3/me", doc(%{first_name: "Grace"}))
      |> json_response(200)

      assert Accounts.get_user!(user.id).first_name == "Grace"
    end

    test "a blank name and an unknown key answer together in one 422", %{
      conn: conn
    } do
      user = insert(:user)

      conn =
        conn
        |> session_conn(user)
        |> patch(~p"/api/v3/me", doc(%{first_name: "", role: "superuser"}))

      body = assert_problem(conn, 422, :invalid)

      assert Enum.sort(Enum.map(body["errors"], & &1["pointer"])) ==
               ["#/data/attributes/first_name", "#/data/attributes/role"]

      assert Accounts.get_user!(user.id).role == :user
    end

    test "the service account is refused", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> Lightning.ServiceAccountHelpers.with_service_account(["users:write"])
        |> elem(0)
        |> patch(~p"/api/v3/me", doc(%{first_name: "Robot"}))

      assert_problem(conn, 403, :forbidden)
    end
  end

  describe "turning experimental features on and off" do
    test "turns them on and off, read back on GET /api/v3/me", %{conn: conn} do
      user = insert(:user)

      body =
        conn
        |> pat_conn(user)
        |> patch(~p"/api/v3/me", doc(%{experimental_features: true}))
        |> json_response(200)

      assert body["data"]["attributes"]["experimental_features"] == true
      assert Accounts.experimental_features_enabled?(Accounts.get_user!(user.id))

      build_conn()
      |> session_conn(user)
      |> patch(~p"/api/v3/me", doc(%{experimental_features: false}))
      |> json_response(200)

      refute Accounts.experimental_features_enabled?(Accounts.get_user!(user.id))
    end

    test "a value that isn't a boolean is a type entry", %{conn: conn} do
      user = insert(:user)

      conn =
        conn
        |> session_conn(user)
        |> patch(~p"/api/v3/me", doc(%{experimental_features: "yes"}))

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/experimental_features",
          "code" => "type",
          "detail" => "must be true or false"
        }
      ])
    end
  end

  describe "changing email" do
    test "takes effect only once the new address is confirmed", %{conn: conn} do
      user = insert(:user, email: "old@example.com")

      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> patch(~p"/api/v3/me", doc(%{email: "new@example.com"}))
        |> json_response(200)

      assert body["data"]["attributes"]["email"] == "old@example.com"
      assert body["data"]["attributes"]["pending_email"] == "new@example.com"
      assert Accounts.get_user!(user.id).email == "old@example.com"

      assert_email_sent(fn email ->
        assert [{_, "old@example.com"}] = email.to
      end)

      assert_email_sent(fn email ->
        assert [{_, "new@example.com"}] = email.to

        [_, token] =
          Regex.run(~r{/profile/confirm_email/([^\s"]+)}, email.text_body)

        send(self(), {:token, token})
      end)

      assert_received {:token, token}

      body =
        build_conn()
        |> session_conn(user)
        |> put(~p"/api/v3/confirmations/#{token}")
        |> json_response(200)

      assert body == %{"data" => %{"confirmed" => "email"}}
      assert Accounts.get_user!(user.id).email == "new@example.com"

      conn =
        build_conn()
        |> session_conn(Accounts.get_user!(user.id))
        |> put(~p"/api/v3/confirmations/#{token}")

      assert_problem(conn, 404, :not_found)
    end

    test "needs a stepped-up session token", %{conn: conn} do
      user = insert(:user)

      conn
      |> session_conn(user)
      |> patch(~p"/api/v3/me", doc(%{email: "new@example.com"}))
      |> assert_problem(403, :step_up_required)

      build_conn()
      |> pat_conn(user)
      |> patch(~p"/api/v3/me", doc(%{email: "new@example.com"}))
      |> assert_problem(403, :forbidden)
    end

    test "the address they have, and a taken one, are refused", %{conn: conn} do
      user = insert(:user)
      other = insert(:user)

      conn
      |> session_conn(user, access_confirmed: true)
      |> patch(~p"/api/v3/me", doc(%{email: user.email}))
      |> assert_problem(422, :invalid)
      |> then(&assert(hd(&1["errors"])["code"] == "unchanged"))

      build_conn()
      |> session_conn(user, access_confirmed: true)
      |> patch(~p"/api/v3/me", doc(%{email: other.email}))
      |> assert_problem(422, :invalid)
      |> then(&assert(hd(&1["errors"])["code"] == "taken"))
    end
  end

  describe "correcting an unconfirmed address" do
    test "sends the link to the corrected address, rate limited", %{conn: conn} do
      user = insert(:user, confirmed_at: nil)

      for n <- 1..3 do
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/v3/me/email_corrections", %{
          email: "fixed-#{n}@example.com"
        })
        |> response(202)
      end

      conn
      |> session_conn(user)
      |> post(~p"/api/v3/me/email_corrections", %{email: "fixed-4@example.com"})
      |> assert_problem(429, :too_many_requests)
    end

    test "a confirmed account is refused", %{conn: conn} do
      user = insert(:user, confirmed_at: DateTime.utc_now())

      conn
      |> session_conn(user)
      |> post(~p"/api/v3/me/email_corrections", %{email: "x@example.com"})
      |> assert_problem(403, :forbidden)
    end
  end

  describe "changing password" do
    test "needs the current password, and revokes other sessions and tokens",
         %{conn: conn} do
      user = insert(:user)
      other_session = Accounts.generate_user_session_token(user)
      pat = Accounts.generate_api_token(user)

      conn =
        conn
        |> session_conn(user)
        |> patch(
          ~p"/api/v3/me",
          doc(%{
            password: "a brand new password",
            current_password: "hello world!"
          })
        )

      json_response(conn, 200)

      assert Lightning.Accounts.User.valid_password?(
               Accounts.get_user!(user.id),
               "a brand new password"
             )

      refute Accounts.get_user_by_session_token(other_session)
      refute Accounts.get_user_by_api_token(pat)

      # The session that changed it keeps working.
      assert get_session(conn, :user_token)
             |> Accounts.get_user_by_session_token()
    end

    test "a wrong current password is a mismatch entry", %{conn: conn} do
      user = insert(:user)

      conn
      |> session_conn(user)
      |> patch(
        ~p"/api/v3/me",
        doc(%{password: "a brand new password", current_password: "wrong one!!"})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/current_password",
          "code" => "mismatch",
          "detail" => "is not valid"
        }
      ])

      assert Lightning.Accounts.User.valid_password?(
               Accounts.get_user!(user.id),
               "hello world!"
             )
    end

    test "a personal access token can't change it", %{conn: conn} do
      user = insert(:user)

      conn
      |> pat_conn(user)
      |> patch(
        ~p"/api/v3/me",
        doc(%{
          password: "a brand new password",
          current_password: "hello world!"
        })
      )
      |> assert_problem(403, :forbidden)
    end
  end
end
