defmodule LightningWeb.API.Me.PasswordTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts
  alias Lightning.Accounts.User

  @old "an old long password"
  @new "a brand new long password"

  setup do
    %{user: insert(:user, hashed_password: Bcrypt.hash_pwd_salt(@old))}
  end

  test "changes it, keeps this session and revokes every other session and token",
       %{conn: conn, user: user} do
    other_session = Accounts.generate_user_session_token(user)
    pat = Accounts.generate_api_token(user)
    conn = session_conn(conn, user, access_confirmed: true)
    this_session = get_session(conn, :user_token)

    conn
    |> patch(~p"/api/users/#{user.id}", %{password: @new, current_password: @old})
    |> json_response(200)

    assert User.valid_password?(Accounts.get_user!(user.id), @new)
    assert Accounts.get_user_by_session_token(this_session)
    refute Accounts.get_user_by_session_token(other_session)
    refute Accounts.get_user_by_api_token(pat)

    conn |> get(~p"/api/me") |> json_response(200)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> pat)
    |> get(~p"/api/me")
    |> assert_problem(401, :invalid_token)
  end

  test "requires the current password", %{conn: conn, user: user} do
    conn = session_conn(conn, user, access_confirmed: true)

    for {body, entry} <- [
          {%{password: @new},
           %{
             "pointer" => "#/current_password",
             "code" => "required",
             "detail" => "can't be blank"
           }},
          {%{password: @new, current_password: "not the password"},
           %{
             "pointer" => "#/current_password",
             "code" => "mismatch",
             "detail" => "does not match password"
           }}
        ] do
      conn
      |> patch(~p"/api/users/#{user.id}", body)
      |> assert_problem(422, :invalid, [entry])
    end

    assert User.valid_password?(Accounts.get_user!(user.id), @old)
  end

  test "needs a stepped-up session token", %{conn: conn, user: user} do
    conn
    |> session_conn(user)
    |> patch(~p"/api/users/#{user.id}", %{password: @new, current_password: @old})
    |> assert_problem(403, :step_up_required, [])

    conn
    |> put_req_header("accept", "application/json")
    |> assign_bearer(user)
    |> patch(~p"/api/users/#{user.id}", %{password: @new, current_password: @old})
    |> assert_problem(403, :forbidden, [])

    assert User.valid_password?(Accounts.get_user!(user.id), @old)
  end

  test "stepping up with the password on POST /api/session lets the change through",
       %{conn: conn, user: user} do
    conn = session_conn(conn, user)

    stepped_up = post(conn, ~p"/api/session", %{password: @old})
    body = json_response(stepped_up, 201)

    assert %{"data" => %{"state" => "signed_in", "stepped_up_until" => until}} =
             body

    assert is_binary(until)

    stepped_up
    |> recycle_session(body["data"]["csrf_token"])
    |> patch(~p"/api/users/#{user.id}", %{password: @new, current_password: @old})
    |> json_response(200)
  end

  test "a wrong password doesn't step up", %{conn: conn, user: user} do
    conn
    |> session_conn(user)
    |> post(~p"/api/session", %{password: "wrong password!"})
    |> assert_problem(401, :invalid_credentials, [])
  end

  defp recycle_session(conn, token) do
    conn
    |> Phoenix.ConnTest.recycle()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("sec-fetch-site", "same-origin")
    |> put_req_header("x-csrf-token", token)
  end
end
