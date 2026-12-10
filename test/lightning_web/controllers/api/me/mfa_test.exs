defmodule LightningWeb.API.Me.MfaTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts

  defp code(secret), do: NimbleTOTP.verification_code(secret)

  defp decode(secret), do: Base.decode32!(secret, padding: false)

  describe "turning MFA on" do
    test "starting set-up answers a secret, and a code for it turns MFA on with ten backup codes",
         %{conn: conn} do
      user = insert(:user)
      conn = session_conn(conn, user)

      %{"data" => %{"secret" => secret, "otpauth_uri" => "otpauth://" <> _}} =
        conn |> post(~p"/api/me/mfa") |> json_response(201)

      refute Accounts.get_user!(user.id).mfa_enabled

      body =
        conn
        |> put(~p"/api/me/mfa", %{secret: secret, code: code(decode(secret))})
        |> json_response(200)

      assert %{"data" => %{"enabled" => true, "backup_codes" => codes}} = body
      assert length(codes) == 10

      assert Enum.all?(
               codes,
               &match?(%{"code" => <<_::binary-size(9)>>, "used_at" => nil}, &1)
             )

      assert Accounts.get_user!(user.id).mfa_enabled
    end

    test "a code that doesn't match the secret is refused", %{conn: conn} do
      user = insert(:user)
      secret = Base.encode32(NimbleTOTP.secret(), padding: false)

      conn
      |> session_conn(user)
      |> put(~p"/api/me/mfa", %{secret: secret, code: "000000"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/code",
          "code" => "mismatch",
          "detail" => "invalid code"
        }
      ])

      refute Accounts.get_user!(user.id).mfa_enabled
    end

    test "only with a session token", %{conn: conn} do
      user = insert(:user)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(user)

      conn |> post(~p"/api/me/mfa") |> assert_problem(403, :forbidden, [])
      conn |> get(~p"/api/me/mfa") |> assert_problem(403, :forbidden, [])
    end
  end

  describe "viewing backup codes" do
    setup do
      user = insert(:user, mfa_enabled: true, user_totp: build(:user_totp))
      {:ok, _} = Accounts.regenerate_user_backup_codes(user)
      %{user: user}
    end

    test "a stepped-up session sees them", %{conn: conn, user: user} do
      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> get(~p"/api/me/mfa")
        |> json_response(200)

      assert %{"data" => %{"enabled" => true, "backup_codes" => [_ | _] = codes}} =
               body

      assert length(codes) == 10
    end

    test "without a step-up they are withheld until the person re-enters a password or code",
         %{conn: conn, user: user} do
      assert conn
             |> session_conn(user)
             |> get(~p"/api/me/mfa")
             |> json_response(200) ==
               %{"data" => %{"enabled" => true, "backup_codes" => nil}}
    end

    test "regenerating replaces them and the old ones stop working", %{
      conn: conn,
      user: user
    } do
      [old | _] = Accounts.list_user_backup_codes(user)

      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> post(~p"/api/me/mfa/backup_codes")
        |> json_response(201)

      new_codes = Enum.map(body["data"]["backup_codes"], & &1["code"])
      assert length(new_codes) == 10
      refute old.code in new_codes
      refute Accounts.valid_user_backup_code?(user, old.code)
      assert Accounts.valid_user_backup_code?(user, hd(new_codes))
    end

    test "regenerating needs a step-up", %{conn: conn, user: user} do
      old = Accounts.list_user_backup_codes(user)

      conn
      |> session_conn(user)
      |> post(~p"/api/me/mfa/backup_codes")
      |> assert_problem(403, :step_up_required, [])

      assert Accounts.list_user_backup_codes(user) == old
    end

    test "a session steps up with an MFA code", %{conn: conn, user: user} do
      totp = Accounts.get_user_totp(user)

      body =
        conn
        |> session_conn(user)
        |> post(~p"/api/session", %{mfa_code: code(totp.secret)})
        |> json_response(201)

      assert is_binary(body["data"]["stepped_up_until"])
    end
  end

  describe "turning MFA off" do
    setup do
      %{user: insert(:user, mfa_enabled: true, user_totp: build(:user_totp))}
    end

    test "with a stepped-up session answers 204", %{conn: conn, user: user} do
      conn
      |> session_conn(user, access_confirmed: true)
      |> delete(~p"/api/me/mfa")
      |> response(204)

      refute Accounts.get_user!(user.id).mfa_enabled
      refute Accounts.get_user_totp(user)
    end

    test "without a step-up is refused", %{conn: conn, user: user} do
      conn
      |> session_conn(user)
      |> delete(~p"/api/me/mfa")
      |> assert_problem(403, :step_up_required, [])

      assert Accounts.get_user!(user.id).mfa_enabled
    end
  end
end
