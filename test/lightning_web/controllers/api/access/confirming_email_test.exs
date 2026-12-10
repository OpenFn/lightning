defmodule LightningWeb.API.Access.ConfirmingEmailTest do
  @moduledoc "ACCESS-03: confirming an email address, resending the link, and the lockout."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserToken
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Repo

  defp require_verification do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn
      :require_email_verification -> true
      flag -> ConfigAPI.check_flag?(flag)
    end)
  end

  defp unconfirmed(hours_ago \\ 1),
    do:
      insert(:user,
        confirmed_at: nil,
        inserted_at: DateTime.add(DateTime.utc_now(), -hours_ago, :hour)
      )

  defp confirmation_token(user) do
    {token, user_token} =
      UserToken.build_email_token(user, "confirm", user.email)

    Repo.insert!(user_token)
    token
  end

  defp confirm(conn, token),
    do: put(conn, ~p"/api/confirmations/#{token}")

  describe "confirming with the emailed link" do
    test "confirms the account of the signed-in person, once" do
      user = unconfirmed()
      token = confirmation_token(user)
      conn = session_conn(build_conn(), user)

      assert json_response(confirm(conn, token), 200) == %{
               "data" => %{"confirmed" => "account"}
             }

      assert Repo.get!(User, user.id).confirmed_at

      conn |> confirm(token) |> assert_problem(404, :not_found)
    end

    test "works for an account already locked out for not confirming" do
      require_verification()
      user = unconfirmed(49)
      assert Accounts.locked_out?(user)
      token = confirmation_token(user)

      conn = build_conn() |> session_conn(user) |> confirm(token)
      assert json_response(conn, 200)["data"]["confirmed"] == "account"

      refute Accounts.locked_out?(Repo.get!(User, user.id))
    end

    test "is not found for someone else's token, or an unknown one" do
      user = unconfirmed()
      other = unconfirmed()
      conn = session_conn(build_conn(), user)

      conn
      |> confirm(confirmation_token(other))
      |> assert_problem(404, :not_found)

      conn |> confirm("not-a-token") |> assert_problem(404, :not_found)

      refute Repo.get!(User, other.id).confirmed_at
    end

    test "confirms a new email address, which replaces the old one" do
      user = insert(:user)

      {token, user_token} =
        UserToken.build_email_token(
          user,
          "change:#{user.email}",
          "new@example.com"
        )

      Repo.insert!(user_token)

      conn = build_conn() |> session_conn(user) |> confirm(token)
      assert json_response(conn, 200)["data"]["confirmed"] == "email"
      assert Repo.get!(User, user.id).email == "new@example.com"
    end

    test "needs a session and its CSRF token" do
      user = unconfirmed()
      token = confirmation_token(user)

      build_conn()
      |> from_own_page()
      |> confirm(token)
      |> assert_session_refused()

      build_conn()
      |> session_conn(user, csrf: false)
      |> confirm(token)
      |> assert_problem(400, :invalid_header)

      refute Repo.get!(User, user.id).confirmed_at
    end
  end

  describe "the lockout" do
    test "an unconfirmed account past its grace period is shut out of the API, where the instance requires it" do
      require_verification()
      user = unconfirmed(49)
      project = insert(:project, project_users: [%{user: user, role: :owner}])

      build_conn()
      |> session_conn(user)
      |> get(~p"/api/projects/#{project.id}")
      |> assert_problem(401, :unauthenticated)

      build_conn()
      |> put_req_header(
        "authorization",
        "Bearer #{Accounts.generate_api_token(user)}"
      )
      |> get(~p"/api/projects/#{project.id}")
      |> Map.get(:status)
      |> Kernel.==(401)
      |> assert()

      conn = build_conn() |> session_conn(user) |> get(~p"/api/session")
      assert json_response(conn, 200)["data"]["state"] == "confirmation_required"
    end

    test "within the grace period, or where the instance doesn't require it, the account works" do
      user = unconfirmed(49)
      project = insert(:project, project_users: [%{user: user, role: :owner}])

      conn =
        build_conn()
        |> session_conn(user)
        |> get(~p"/api/projects/#{project.id}")

      assert json_response(conn, 200)

      require_verification()
      young = unconfirmed(1)
      insert(:project_user, project: project, user: young, role: :viewer)

      conn =
        build_conn()
        |> session_conn(young)
        |> get(~p"/api/projects/#{project.id}")

      assert json_response(conn, 200)
    end
  end

  describe "resending the link" do
    test "signed in, sends it, and refuses a fourth within 15 minutes" do
      require_verification()
      user = unconfirmed(49)
      conn = session_conn(build_conn(), user)

      for _ <- 1..3 do
        assert conn |> post(~p"/api/confirmations") |> response(202) == ""
        assert_email_sent()
      end

      conn
      |> post(~p"/api/confirmations")
      |> assert_problem(429, :too_many_requests)

      refute_email_sent()
    end

    test "by email always answers 202, and sends only to an unconfirmed account" do
      user = unconfirmed()

      confirmed = insert(:user, confirmed_at: DateTime.utc_now())

      for email <- [user.email, "nobody@example.com", confirmed.email] do
        conn =
          build_conn()
          |> from_own_page()
          |> post(~p"/api/confirmations", Jason.encode!(%{email: email}))

        assert response(conn, 202) == ""
      end

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == user.email
      end)

      refute_email_sent()
    end

    test "with neither a session nor an email is unauthenticated" do
      build_conn()
      |> from_own_page()
      |> post(~p"/api/confirmations")
      |> assert_session_refused()
    end
  end
end
