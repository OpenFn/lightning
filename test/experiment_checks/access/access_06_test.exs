defmodule LightningWeb.ExperimentChecks.Access.Access06Test do
  @moduledoc """
  ACCESS-06: User can reset a forgotten password.

  Spec: `POST /api/password_resets` and `PUT /api/password_resets/:token`,
  account.md.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]
  import Swoosh.TestAssertions

  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  # The password the user factory sets.
  @old_password "hello world!"
  @new_password "a brand new password"

  # The token a password reset email carries, stored as Lightning stores the
  # ones it emails.
  defp reset_token(user) do
    {token, changeset} =
      UserToken.build_email_token(user, "reset_password", user.email)

    Repo.insert!(changeset)
    token
  end

  defp sign_in(email, password) do
    build_conn()
    |> from_own_page()
    |> post(
      "/api/session",
      Jason.encode!(%{"email" => email, "password" => password})
    )
  end

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  @tag story: "ACCESS-06", story_line: "story"
  test "ACCESS-06 story user resets a forgotten password" do
    user = insert(:user)

    request =
      build_conn()
      |> from_own_page()
      |> post("/api/password_resets", Jason.encode!(%{"email" => user.email}))

    assert request.status == 202
    assert request.resp_body == ""

    assert_email_sent(fn email ->
      Enum.any?(email.to, fn {_name, address} -> address == user.email end)
    end)

    token = reset_token(user)

    reset =
      build_conn()
      |> from_own_page()
      |> put(
        "/api/password_resets/#{token}",
        Jason.encode!(%{"password" => @new_password})
      )

    assert reset.status == 204
    assert reset.resp_body == ""

    assert sign_in(user.email, @new_password).status == 201

    old = sign_in(user.email, @old_password)
    assert old.status == 401
    assert Jason.decode!(old.resp_body)["code"] == "invalid_credentials"

    # The link works once.
    again =
      build_conn()
      |> from_own_page()
      |> put(
        "/api/password_resets/#{token}",
        Jason.encode!(%{"password" => "yet another password"})
      )

    assert again.status == 404
    assert Jason.decode!(again.resp_body)["code"] == "not_found"
  end

  @tag story: "ACCESS-06", story_line: "req:1"
  test "ACCESS-06 req:1 revokes all sessions and personal access tokens" do
    user = insert(:user)

    pat =
      build(:user_token, user: user)
      |> with_personal_access_token()
      |> insert()

    bearer = fn ->
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{pat.token}")
      |> get("/api/projects")
    end

    signed_in = sign_in(user.email, @old_password)
    assert signed_in.status == 201

    before = signed_in |> follow() |> get("/api/session")
    assert before.status == 200
    assert %{"state" => "signed_in"} = Jason.decode!(before.resp_body)["data"]
    assert bearer.().status == 200

    token = reset_token(user)

    reset =
      build_conn()
      |> from_own_page()
      |> put(
        "/api/password_resets/#{token}",
        Jason.encode!(%{"password" => @new_password})
      )

    assert reset.status == 204

    # It doesn't sign them in either.
    assert reset |> follow() |> get("/api/session") |> Map.fetch!(:status) == 401

    after_reset = before |> follow() |> get("/api/session")
    assert after_reset.status == 401

    revoked = bearer.()
    assert revoked.status == 401
  end
end
