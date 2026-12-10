defmodule LightningWeb.API.V3.Account.MfaTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts
  alias Lightning.Repo

  defp settings_doc(attrs),
    do: %{"data" => %{"type" => "mfa-settings", "attributes" => attrs}}

  defp token_conn(user) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header(
      "authorization",
      "Bearer " <> Accounts.generate_api_token(user)
    )
  end

  defp with_mfa(user) do
    secret = NimbleTOTP.secret()

    {:ok, _totp} =
      Accounts.upsert_user_totp(
        %Lightning.Accounts.UserTOTP{user_id: user.id, secret: secret},
        %{code: NimbleTOTP.verification_code(secret)}
      )

    Repo.reload!(user)
  end

  describe "enabling MFA" do
    test "starting gives a secret and its otpauth URI, and saves nothing" do
      user = insert(:user)

      body =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/v3/me/mfa")
        |> json_response(201)

      assert %{
               "data" => %{
                 "type" => "mfa-setups",
                 "attributes" => %{
                   "secret" => secret,
                   "otpauth_uri" => "otpauth://totp/" <> _rest
                 }
               }
             } = body

      assert {:ok, _raw} = Base.decode32(secret, padding: false)
      refute Repo.reload!(user).mfa_enabled
    end

    test "a matching code turns it on, issues ten backup codes and shows them" do
      user = insert(:user)
      secret = NimbleTOTP.secret()
      encoded = Base.encode32(secret, padding: false)

      conn =
        build_conn()
        |> session_conn(user)
        |> put(
          ~p"/api/v3/me/mfa",
          settings_doc(%{
            "secret" => encoded,
            "code" => NimbleTOTP.verification_code(secret)
          })
        )

      body = json_response(conn, 200)
      assert body["data"]["attributes"]["enabled"] == true
      codes = body["data"]["attributes"]["backup_codes"]
      assert length(codes) == 10
      assert Enum.all?(codes, &(&1["used_at"] == nil))

      assert Repo.reload!(user).mfa_enabled
      assert Accounts.get_user_totp(user).secret == secret
    end

    test "a code that doesn't match is a mismatch entry, and nothing is saved" do
      user = insert(:user)
      secret = NimbleTOTP.secret()

      conn =
        build_conn()
        |> session_conn(user)
        |> put(
          ~p"/api/v3/me/mfa",
          settings_doc(%{
            "secret" => Base.encode32(secret, padding: false),
            "code" => "000000"
          })
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/code",
          "code" => "mismatch",
          "detail" => "does not match the secret"
        }
      ])

      refute Repo.reload!(user).mfa_enabled
      assert Accounts.list_user_backup_codes(user) == []
    end

    test "every MFA route takes only a session token" do
      user = insert(:user)

      for {verb, path} <- [
            {:get, "/api/v3/me/mfa"},
            {:post, "/api/v3/me/mfa"},
            {:put, "/api/v3/me/mfa"},
            {:delete, "/api/v3/me/mfa"},
            {:post, "/api/v3/me/mfa/backup_codes"}
          ] do
        conn = user |> token_conn() |> dispatch(@endpoint, verb, path, nil)
        assert_problem(conn, 403, :forbidden, [])
      end
    end
  end

  describe "viewing backup codes" do
    test "a stepped-up session sees them" do
      user = with_mfa(insert(:user))
      codes = Accounts.list_user_backup_codes(user)

      body =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> get(~p"/api/v3/me/mfa")
        |> json_response(200)

      assert body == %{
               "data" => %{
                 "type" => "mfa-settings",
                 "id" => user.id,
                 "attributes" => %{
                   "enabled" => true,
                   "backup_codes" =>
                     codes
                     |> Enum.sort_by(& &1.code)
                     |> Enum.map(&%{"code" => &1.code, "used_at" => nil})
                 },
                 "links" => %{
                   "self" => "#{LightningWeb.Endpoint.url()}/api/v3/me/mfa"
                 }
               }
             }
    end

    test "a session that hasn't stepped up gets no codes until it re-enters a password" do
      user = with_mfa(insert(:user))
      conn = session_conn(build_conn(), user)

      body = conn |> get(~p"/api/v3/me/mfa") |> json_response(200)
      assert body["data"]["attributes"]["enabled"] == true
      assert body["data"]["attributes"]["backup_codes"] == nil
    end
  end

  describe "stepping up" do
    test "a password or an MFA code steps a signed-in session up; a wrong one is refused" do
      user = with_mfa(insert(:user))

      # Turning MFA on used this window's code, which can't be used twice.
      totp =
        user
        |> Accounts.get_user_totp()
        |> Ecto.Changeset.change(last_totp_at: nil)
        |> Repo.update!()

      conn =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/session", %{"password" => "hello world!"})

      assert json_response(conn, 201)
      assert LightningWeb.API.StepUp.stepped_up?(conn, user)

      conn =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/session", %{
          "mfa_code" => NimbleTOTP.verification_code(totp.secret)
        })

      assert json_response(conn, 201)
      assert LightningWeb.API.StepUp.stepped_up?(conn, user)

      conn =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/session", %{"password" => "wrong password"})

      assert_problem(conn, 401, :invalid_credentials, [])
      refute LightningWeb.API.StepUp.stepped_up?(conn, user)
    end
  end

  describe "regenerating backup codes" do
    test "replaces every code, and the old ones stop working" do
      user = with_mfa(insert(:user))
      [old | _rest] = Accounts.list_user_backup_codes(user)

      body =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> post(~p"/api/v3/me/mfa/backup_codes")
        |> json_response(201)

      new_codes =
        Enum.map(body["data"]["attributes"]["backup_codes"], & &1["code"])

      assert length(new_codes) == 10
      refute old.code in new_codes
      refute Accounts.valid_user_backup_code?(user, old.code)
      assert Accounts.valid_user_backup_code?(user, hd(new_codes))
    end

    test "needs a stepped-up session, and MFA turned on" do
      user = with_mfa(insert(:user))
      before = Accounts.list_user_backup_codes(user)

      conn =
        build_conn()
        |> session_conn(user)
        |> post(~p"/api/v3/me/mfa/backup_codes")

      assert_problem(conn, 403, :step_up_required, [])
      assert Accounts.list_user_backup_codes(user) == before

      no_mfa = insert(:user)

      conn =
        build_conn()
        |> session_conn(no_mfa, access_confirmed: true)
        |> post(~p"/api/v3/me/mfa/backup_codes")

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "disabling MFA" do
    test "a stepped-up session turns it off" do
      user = with_mfa(insert(:user))

      conn =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> delete(~p"/api/v3/me/mfa")

      assert response(conn, 204) == ""
      refute Repo.reload!(user).mfa_enabled
      assert Accounts.get_user_totp(user) == nil
    end

    test "a session that hasn't stepped up is refused, and MFA stays on" do
      user = with_mfa(insert(:user))

      conn =
        build_conn()
        |> session_conn(user)
        |> delete(~p"/api/v3/me/mfa")

      assert_problem(conn, 403, :step_up_required, [])
      assert Repo.reload!(user).mfa_enabled
    end
  end
end
