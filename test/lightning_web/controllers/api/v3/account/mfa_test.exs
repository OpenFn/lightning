defmodule LightningWeb.API.V3.Account.MfaTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  alias Lightning.Accounts

  defp mfa_user do
    user = insert(:user, mfa_enabled: true)
    insert(:user_totp, user: user)
    insert_list(10, :backup_code, user: user)
    user
  end

  defp codes(body), do: get_in(body, ["data", "attributes", "backup_codes"])

  describe "setting up MFA" do
    test "starts with a secret, then turns on with a code and issues backup codes",
         %{conn: conn} do
      user = insert(:user)

      setup_body =
        conn
        |> session_conn(user)
        |> post(~p"/api/v3/me/mfa")
        |> json_response(201)

      assert %{"secret" => secret, "otpauth_uri" => "otpauth://totp/" <> _} =
               setup_body["data"]

      refute Accounts.get_user!(user.id).mfa_enabled

      raw = Base.decode32!(secret, padding: false)
      code = NimbleTOTP.verification_code(raw)

      body =
        build_conn()
        |> session_conn(user)
        |> put(~p"/api/v3/me/mfa", %{
          data: %{
            type: "mfa-settings",
            attributes: %{secret: secret, code: code}
          }
        })
        |> json_response(200)

      assert body["data"]["attributes"]["enabled"] == true
      assert length(codes(body)) == 10
      assert Accounts.get_user!(user.id).mfa_enabled
      assert Accounts.get_user_totp(user).secret == raw
    end

    test "a code that doesn't match is a mismatch entry", %{conn: conn} do
      user = insert(:user)
      secret = Base.encode32(NimbleTOTP.secret(), padding: false)

      conn
      |> session_conn(user)
      |> put(~p"/api/v3/me/mfa", %{
        data: %{
          type: "mfa-settings",
          attributes: %{secret: secret, code: "000000"}
        }
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/code",
          "code" => "mismatch",
          "detail" => "invalid code"
        }
      ])

      refute Accounts.get_user!(user.id).mfa_enabled
    end

    test "a personal access token can't set it up", %{conn: conn} do
      user = insert(:user)

      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(user)
      |> post(~p"/api/v3/me/mfa")
      |> assert_problem(403, :forbidden)
    end
  end

  describe "viewing backup codes" do
    test "shows them to a stepped-up session", %{conn: conn} do
      user = mfa_user()

      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> get(~p"/api/v3/me/mfa")
        |> json_response(200)

      assert length(codes(body)) == 10
    end

    test "hides them until the person re-enters their password or a code",
         %{conn: conn} do
      user = mfa_user()

      body =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/mfa")
        |> json_response(200)

      assert body["data"]["attributes"] == %{
               "enabled" => true,
               "backup_codes" => nil
             }
    end

    test "stepping up with the password through POST /api/session shows them",
         %{conn: conn} do
      user = mfa_user()
      conn = session_conn(conn, user)

      conn = post(conn, ~p"/api/session", %{password: "hello world!"})
      assert json_response(conn, 201)

      body =
        conn
        |> recycle()
        |> put_req_header("sec-fetch-site", "same-origin")
        |> put_req_header("accept", "application/json")
        |> get(~p"/api/v3/me/mfa")
        |> json_response(200)

      assert length(codes(body)) == 10
    end

    test "a wrong password doesn't step up", %{conn: conn} do
      user = mfa_user()

      conn
      |> session_conn(user)
      |> post(~p"/api/session", %{password: "not the password"})
      |> assert_problem(401, :invalid_credentials)
    end
  end

  describe "regenerating backup codes" do
    test "replaces them, and the old ones stop working", %{conn: conn} do
      user = mfa_user()
      [old | _] = Accounts.list_user_backup_codes(user)

      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> post(~p"/api/v3/me/mfa/backup_codes")
        |> json_response(201)

      new_codes = Enum.map(codes(body), & &1["code"])
      assert length(new_codes) == 10
      refute old.code in new_codes
      refute Accounts.valid_user_backup_code?(user, old.code)
      assert Accounts.valid_user_backup_code?(user, hd(new_codes))
    end

    test "needs a stepped-up session", %{conn: conn} do
      user = mfa_user()

      conn
      |> session_conn(user)
      |> post(~p"/api/v3/me/mfa/backup_codes")
      |> assert_problem(403, :step_up_required)
    end

    test "is not found without MFA", %{conn: conn} do
      conn
      |> session_conn(insert(:user), access_confirmed: true)
      |> post(~p"/api/v3/me/mfa/backup_codes")
      |> assert_problem(404, :not_found)
    end
  end

  describe "turning MFA off" do
    test "with a stepped-up session", %{conn: conn} do
      user = mfa_user()

      conn
      |> session_conn(user, access_confirmed: true)
      |> delete(~p"/api/v3/me/mfa")
      |> response(204)

      refute Accounts.get_user!(user.id).mfa_enabled
      refute Accounts.get_user_totp(user)
    end

    test "needs a stepped-up session", %{conn: conn} do
      user = mfa_user()

      conn
      |> session_conn(user)
      |> delete(~p"/api/v3/me/mfa")
      |> assert_problem(403, :step_up_required)

      assert Accounts.get_user!(user.id).mfa_enabled
    end

    test "is not found when it is already off", %{conn: conn} do
      conn
      |> session_conn(insert(:user), access_confirmed: true)
      |> delete(~p"/api/v3/me/mfa")
      |> assert_problem(404, :not_found)
    end
  end
end
