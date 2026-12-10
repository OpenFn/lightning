Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Profile.Profile04Test do
  @moduledoc """
  PROFILE-04: User can enable multi-factor authentication.

  Spec: `POST /api/me/mfa` (session token) answers 201 with a `secret` and an
  `otpauth_uri`; `PUT /api/me/mfa` with that secret and a code turns MFA on
  and answers 200 with the settings. The first time, it creates ten backup
  codes and steps the session up so `GET /api/me/mfa` shows them.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Profile.Helpers

  defp enable_mfa(user) do
    session = signed_in!(user)

    {start, session} = session_call(session, :post, "/api/me/mfa")
    assert start.status == 201
    secret_b32 = data(start)["secret"]
    assert is_binary(secret_b32)
    assert String.starts_with?(data(start)["otpauth_uri"], "otpauth://")

    secret = secret_from(data(start)["otpauth_uri"], secret_b32)

    {resp, session} =
      session_call(session, :put, "/api/me/mfa", %{
        "secret" => secret_b32,
        "code" => totp_code(secret)
      })

    {resp, session}
  end

  # The spec doesn't say how `secret` is encoded. An authenticator reads the
  # base32 `secret` in `otpauth_uri`, so take the key from there, as a person's
  # authenticator would. `secret` itself is sent back as it came.
  defp secret_from(uri, fallback) do
    encoded =
      case URI.parse(uri).query do
        nil -> fallback
        q -> Map.get(URI.decode_query(q), "secret", fallback)
      end

    case Base.decode32(String.upcase(encoded), padding: false) do
      {:ok, raw} -> raw
      :error -> encoded
    end
  end

  @tag story: "PROFILE-04", story_line: "story"
  test "PROFILE-04 story a user turns on multi-factor authentication" do
    user = confirmed_user()

    {resp, session} = enable_mfa(user)

    assert resp.status == 200
    assert data(resp)["enabled"] == true
    assert reload_user(user).mfa_enabled == true

    settings = sreq(session, :get, "/api/me/mfa")
    assert settings.status == 200
    assert data(settings)["enabled"] == true
  end

  @tag story: "PROFILE-04", story_line: "req:1"
  test "PROFILE-04 req:1 backup codes are issued" do
    user = confirmed_user()

    {resp, session} = enable_mfa(user)
    assert resp.status == 200

    assert length(backup_code_values(user)) == 10

    settings = sreq(session, :get, "/api/me/mfa")
    assert settings.status == 200
    codes = data(settings)["backup_codes"]
    assert is_list(codes)
    assert length(codes) == 10

    assert codes |> Enum.map(& &1["code"]) |> Enum.sort() ==
             backup_code_values(user)
  end

  @tag story: "PROFILE-04", story_line: "cross:auth.missing_grant"
  test "PROFILE-04 cross:auth.missing_grant a personal access token can't set up MFA" do
    user = confirmed_user()
    token = pat(user)

    start = bearer(token, :post, "/api/me/mfa")
    assert start.status == 403
    assert error_code(start) == "forbidden"

    secret = NimbleTOTP.secret()

    turn_on =
      bearer(token, :put, "/api/me/mfa", %{
        "secret" => Base.encode32(secret, padding: false),
        "code" => totp_code(secret)
      })

    assert turn_on.status == 403
    assert error_code(turn_on) == "forbidden"
    assert reload_user(user).mfa_enabled == false
  end
end
