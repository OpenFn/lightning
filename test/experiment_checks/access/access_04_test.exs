defmodule LightningWeb.ExperimentChecks.Access.Access04Test do
  @moduledoc """
  ACCESS-04: User can log in with email and password.

  Spec: `POST /api/session` and `GET /api/session`, account.md.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]

  # The password the user factory sets.
  @password "hello world!"

  defp sign_in(conn, params),
    do: conn |> from_own_page() |> post("/api/session", Jason.encode!(params))

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  defp with_csrf(conn, session) do
    case Jason.decode!(session.resp_body)["data"] do
      %{"csrf_token" => token} when is_binary(token) ->
        put_req_header(conn, "x-csrf-token", token)

      _ ->
        conn
    end
  end

  @tag story: "ACCESS-04", story_line: "story"
  test "ACCESS-04 story user logs in with email and password", %{conn: conn} do
    user = insert(:user)

    conn = sign_in(conn, %{"email" => user.email, "password" => @password})

    assert conn.status == 201
    assert get_resp_header(conn, "set-cookie") != []

    session = conn |> follow() |> get("/api/session")
    assert session.status == 200
    user_id = user.id

    assert %{"state" => "signed_in", "user_id" => ^user_id} =
             Jason.decode!(session.resp_body)["data"]

    # A wrong password is refused.
    wrong =
      sign_in(build_conn(), %{
        "email" => user.email,
        "password" => "not the password"
      })

    assert wrong.status == 401
    assert Jason.decode!(wrong.resp_body)["code"] == "invalid_credentials"
  end

  @tag story: "ACCESS-04", story_line: "req:1"
  test "ACCESS-04 req:1 users with MFA are asked for a code", %{conn: conn} do
    user = insert(:user, mfa_enabled: true, user_totp: build(:user_totp))

    conn = sign_in(conn, %{"email" => user.email, "password" => @password})

    assert conn.status == 401
    assert Jason.decode!(conn.resp_body)["code"] == "mfa_required"

    pending = conn |> follow() |> get("/api/session")
    assert pending.status == 200

    assert %{"state" => "mfa_required"} =
             Jason.decode!(pending.resp_body)["data"]

    code = NimbleTOTP.verification_code(user.user_totp.secret)

    conn =
      pending
      |> follow()
      |> with_csrf(pending)
      |> post("/api/session", Jason.encode!(%{"mfa_code" => code}))

    assert conn.status == 201

    session = conn |> follow() |> get("/api/session")
    assert session.status == 200
    user_id = user.id

    assert %{"state" => "signed_in", "user_id" => ^user_id} =
             Jason.decode!(session.resp_body)["data"]
  end

  @tag story: "ACCESS-04", story_line: "scen:record.scheduled_for_deletion"
  test "ACCESS-04 scen:record.scheduled_for_deletion login is refused", %{
    conn: conn
  } do
    user =
      insert(:user,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7 * 86_400)
          |> DateTime.truncate(:second)
      )

    conn = sign_in(conn, %{"email" => user.email, "password" => @password})

    assert conn.status == 401
    body = Jason.decode!(conn.resp_body)
    assert body["code"] == "invalid_credentials"

    # The same answer as for an unknown email, so it can't find accounts.
    unknown =
      sign_in(build_conn(), %{
        "email" => "nobody@example.com",
        "password" => @password
      })

    assert unknown.status == 401
    assert Jason.decode!(unknown.resp_body) == body

    session = conn |> follow() |> get("/api/session")
    assert session.status == 401
  end
end
