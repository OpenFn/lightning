defmodule LightningWeb.API.Access.LoggingInAndOutTest do
  @moduledoc """
  ACCESS-04 (logging in with email and password) and ACCESS-07 (logging out),
  through `POST` and `DELETE /api/session`.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  @password "hello world!"

  defp sign_in(body),
    do:
      build_conn()
      |> from_own_page()
      |> post(~p"/api/session", Jason.encode!(body))

  describe "ACCESS-04 logging in with email and password" do
    test "signs in" do
      user = insert(:user)
      conn = sign_in(%{email: user.email, password: @password})

      assert %{"state" => "signed_in", "user_id" => id} =
               json_response(conn, 201)["data"]

      assert id == user.id
    end

    test "asks a user with MFA for a code, then signs in with it" do
      user = insert(:user, mfa_enabled: true, user_totp: build(:user_totp))

      conn = sign_in(%{email: user.email, password: @password})
      assert_problem(conn, 401, :mfa_required)

      conn = conn |> recycle() |> from_own_page() |> get(~p"/api/session")
      assert json_response(conn, 200)["data"]["state"] == "mfa_required"
      csrf = json_response(conn, 200)["data"]["csrf_token"]

      code = NimbleTOTP.verification_code(user.user_totp.secret)

      conn =
        conn
        |> recycle()
        |> from_own_page()
        |> put_req_header("x-csrf-token", csrf)
        |> post(~p"/api/session", Jason.encode!(%{mfa_code: code}))

      assert json_response(conn, 201)["data"]["state"] == "signed_in"
    end

    test "record.scheduled_for_deletion: login is refused, as any failed sign-in is" do
      user = insert(:user, scheduled_deletion: DateTime.utc_now())

      %{email: user.email, password: @password}
      |> sign_in()
      |> assert_problem(401, :invalid_credentials)

      %{email: user.email, password: "wrong password"}
      |> sign_in()
      |> assert_problem(401, :invalid_credentials)
    end
  end

  describe "ACCESS-07 logging out" do
    test "ends the session, so it no longer reaches the API" do
      user = insert(:user)
      conn = session_conn(build_conn(), user)

      assert conn |> delete(~p"/api/session") |> response(204) == ""

      conn |> get(~p"/api/session") |> assert_session_refused()
      conn |> get(~p"/api/projects") |> assert_problem(401, :unauthenticated)
    end

    test "answers 204 when there is no session" do
      assert build_conn()
             |> from_own_page()
             |> delete(~p"/api/session")
             |> response(204) ==
               ""
    end
  end
end
