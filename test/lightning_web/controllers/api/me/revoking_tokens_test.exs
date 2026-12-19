defmodule LightningWeb.API.Me.RevokingTokensTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import LightningWeb.API.SpecHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts.UserToken
  alias Lightning.Repo
  alias Lightning.ServiceAccount.AccessToken

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    %{
      conn: put_req_header(conn, "accept", "application/json"),
      user: insert(:user)
    }
  end

  defp personal_access_token(user) do
    build(:user_token, user: user)
    |> with_personal_access_token()
    |> insert()
  end

  # Every answer, refusals included, is held to the spec as well as to the
  # test's own assertions.
  defp revoke(conn, id) do
    conn
    |> delete(~p"/api/me/tokens/#{id}")
    |> tap(&assert_spec_response(&1, &1.status))
  end

  defp with_token(conn, %UserToken{token: value}), do: assign_bearer(conn, value)

  defp kept?(%UserToken{id: id}), do: Repo.get(UserToken, id) != nil

  defp assert_refused_token(conn) do
    assert_unauthenticated(conn, :invalid_token, [
      ~s(Bearer error="invalid_token")
    ])
  end

  describe "revoking" do
    test "revokes a token from Lightning's own app, which is refused from its next request, and leaves the others",
         %{conn: conn, user: user} do
      revoked = personal_access_token(user)
      other = personal_access_token(user)

      response = conn |> session_conn(user) |> revoke(revoked.id)

      assert response.status == 204
      assert response.resp_body == ""
      refute kept?(revoked)
      assert kept?(other)

      conn
      |> with_token(revoked)
      |> get(~p"/api/me")
      |> assert_refused_token()

      assert conn
             |> with_token(other)
             |> get(~p"/api/me")
             |> json_response(200)
    end

    test "lets a personal access token revoke itself, refused from the next request",
         %{conn: conn, user: user} do
      token = personal_access_token(user)

      assert conn |> with_token(token) |> revoke(token.id) |> response(204)
      refute kept?(token)

      conn
      |> with_token(token)
      |> get(~p"/api/me")
      |> assert_refused_token()
    end

    test "lets a personal access token revoke another of its owner's tokens",
         %{conn: conn, user: user} do
      caller = personal_access_token(user)
      other = personal_access_token(user)

      assert conn |> with_token(caller) |> revoke(other.id) |> response(204)
      refute kept?(other)
      assert kept?(caller)
    end
  end

  describe "refusals" do
    test "answers 404 for another person's token and an id no token has, and 400 for one that isn't a UUID",
         %{conn: conn, user: user} do
      someone_elses = personal_access_token(insert(:user))
      own = personal_access_token(user)

      for {id, status, code, entries} <- [
            {someone_elses.id, 404, :not_found, []},
            {Ecto.UUID.generate(), 404, :not_found, []},
            {"not-a-uuid", 400, :invalid_parameter,
             [not_a_uuid_entry(%{"path" => "id"})]}
          ] do
        conn
        |> session_conn(user)
        |> revoke(id)
        |> assert_problem(status, code, entries)
      end

      assert kept?(someone_elses)
      assert kept?(own)
    end

    test "answers 404 for the caller's own sessions, sign-in and email tokens, and keeps them",
         %{conn: conn, user: user} do
      others =
        for context <- [
              "session",
              "sudo_session",
              "auth",
              "confirm",
              "reset_password",
              "change:#{user.email}"
            ],
            do: insert(:user_token, user: user, context: context)

      for token <- others do
        conn
        |> session_conn(user)
        |> revoke(token.id)
        |> assert_problem(404, :not_found, [])
      end

      assert Enum.all?(others, &kept?/1)
    end
  end

  describe "revoking twice" do
    # One statement deletes the token, so a revoke that loses a race with
    # another finds nothing and answers as this second request does.
    test "a token already revoked answers 404", %{conn: conn, user: user} do
      token = personal_access_token(user)

      assert conn |> session_conn(user) |> revoke(token.id) |> response(204)

      conn
      |> session_conn(user)
      |> revoke(token.id)
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "refuses the service account and a repo connection the same way for an existing token, an unknown id and a malformed one",
         %{conn: conn, user: user} do
      token = personal_access_token(user)

      {service_account, _account} =
        with_service_account(conn, AccessToken.scopes())

      repo_connection =
        assign_bearer(conn, insert(:project_repo_connection).access_token)

      for caller <- [service_account, repo_connection],
          id <- [token.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller |> revoke(id) |> assert_problem(403, :forbidden, [])
      end

      assert kept?(token)
    end

    test "treats a session still waiting for its MFA code as no session", %{
      conn: conn,
      user: user
    } do
      token = personal_access_token(user)

      conn
      |> session_conn(user, mfa_pending: true)
      |> revoke(token.id)
      |> assert_problem(401, :unauthenticated, [])

      assert kept?(token)
    end

    test "refuses a session's revoke without its CSRF token, and one from another site",
         %{conn: conn, user: user} do
      token = personal_access_token(user)

      conn
      |> session_conn(user, csrf: false)
      |> revoke(token.id)
      |> assert_problem(400, :invalid_header, [
        %{
          "header" => "x-csrf-token",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      conn
      |> session_conn(user, origin: :cross)
      |> revoke(token.id)
      |> assert_problem(401, :unauthenticated, [])

      assert kept?(token)
    end
  end
end
