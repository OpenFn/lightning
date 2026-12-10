defmodule LightningWeb.API.V3.Account.TokensGithubDeletionTest do
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.SessionHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Mox

  alias Lightning.Accounts

  setup :verify_on_exit!

  defp pat_conn(conn, token) do
    conn
    |> put_req_header("accept", "application/json")
    |> assign_bearer(token)
  end

  describe "creating a personal access token" do
    test "shows the whole token once, and it works", %{conn: conn} do
      user = insert(:user)

      body =
        conn
        |> session_conn(user, access_confirmed: true)
        |> post(~p"/api/v3/me/tokens")
        |> json_response(201)

      assert %{
               "type" => "personal-access-tokens",
               "id" => id,
               "attributes" => %{"token" => token, "last_used_at" => nil}
             } = body["data"]

      assert Accounts.get_user_by_api_token(token).id == user.id

      listed =
        build_conn()
        |> pat_conn(token)
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)

      assert [%{"id" => ^id, "attributes" => %{"token" => "..." <> masked}}] =
               listed["data"]

      refute masked == token
    end

    test "needs a stepped-up session token", %{conn: conn} do
      user = insert(:user)

      conn
      |> session_conn(user)
      |> post(~p"/api/v3/me/tokens")
      |> assert_problem(403, :step_up_required)

      build_conn()
      |> pat_conn(Accounts.generate_api_token(user))
      |> post(~p"/api/v3/me/tokens")
      |> assert_problem(403, :forbidden)
    end
  end

  describe "deleting a personal access token" do
    test "it stops working at once, even when it deletes itself", %{conn: conn} do
      user = insert(:user)
      {:ok, entry} = Accounts.create_personal_access_token(user)

      conn
      |> pat_conn(entry.token)
      |> delete(~p"/api/v3/me/tokens/#{entry.id}")
      |> response(204)

      refute Accounts.get_user_by_api_token(entry.token)

      build_conn()
      |> pat_conn(entry.token)
      |> get(~p"/api/v3/me")
      |> assert_problem(401, :invalid_token)
    end

    test "someone else's, an unknown id and a malformed id", %{conn: conn} do
      user = insert(:user)
      {:ok, others} = Accounts.create_personal_access_token(insert(:user))

      for id <- [others.id, Ecto.UUID.generate()] do
        build_conn()
        |> session_conn(user)
        |> delete(~p"/api/v3/me/tokens/#{id}")
        |> assert_problem(404, :not_found, [])
      end

      conn
      |> session_conn(user)
      |> delete(~p"/api/v3/me/tokens/not-a-uuid")
      |> assert_problem(400, :invalid_parameter)

      assert Accounts.get_user_by_api_token(others.token)
    end
  end

  describe "connecting GitHub" do
    test "gives where to send the browser, and whether it is connected", %{
      conn: conn
    } do
      user = insert(:user)

      body =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/github_connection")
        |> json_response(200)

      assert %{"connected" => false, "connect_url" => url} = body["data"]
      assert url =~ "https://github.com/login/oauth/authorize?"
      assert url =~ "oauth%2Fgithub%2Fcallback"
    end

    test "isn't offered when the instance has no GitHub app", %{conn: conn} do
      config = Application.get_env(:lightning, :github_app)

      Application.put_env(
        :lightning,
        :github_app,
        Keyword.delete(config, :app_id)
      )

      on_exit(fn -> Application.put_env(:lightning, :github_app, config) end)

      conn
      |> session_conn(insert(:user))
      |> get(~p"/api/v3/me/github_connection")
      |> assert_problem(501, :not_implemented, [])
    end
  end

  describe "disconnecting GitHub" do
    test "forgets the token and asks GitHub to revoke it", %{conn: conn} do
      user =
        insert(:user,
          github_oauth_token: %{
            "access_token" => "access",
            "refresh_token" => "refresh",
            "expires_at" => DateTime.add(DateTime.utc_now(), 3600)
          }
        )

      expect(Lightning.Tesla.Mock, :call, fn %{method: :delete}, _opts ->
        {:ok, %Tesla.Env{status: 204}}
      end)

      conn
      |> session_conn(user)
      |> delete(~p"/api/v3/me/github_connection")
      |> response(204)

      refute Accounts.get_user!(user.id).github_oauth_token
    end

    test "answers 204 when nothing was connected", %{conn: conn} do
      conn
      |> session_conn(insert(:user))
      |> delete(~p"/api/v3/me/github_connection")
      |> response(204)
    end
  end

  describe "deleting your own account" do
    test "disables it and revokes its sessions and tokens at once", %{
      conn: conn
    } do
      user = insert(:user)
      other_session = Accounts.generate_user_session_token(user)
      pat = Accounts.generate_api_token(user)

      conn
      |> session_conn(user, access_confirmed: true)
      |> delete(~p"/api/v3/me")
      |> response(204)

      user = Accounts.get_user!(user.id)
      assert user.disabled
      assert user.scheduled_deletion
      refute Accounts.get_user_by_session_token(other_session)
      refute Accounts.get_user_by_api_token(pat)
    end

    test "needs a stepped-up session token", %{conn: conn} do
      user = insert(:user)

      conn
      |> session_conn(user)
      |> delete(~p"/api/v3/me")
      |> assert_problem(403, :step_up_required)

      build_conn()
      |> pat_conn(Accounts.generate_api_token(user))
      |> delete(~p"/api/v3/me")
      |> assert_problem(403, :forbidden)

      refute Accounts.get_user!(user.id).scheduled_deletion
    end

    test "a superuser is refused", %{conn: conn} do
      user = insert(:user, role: :superuser)

      conn
      |> session_conn(user, access_confirmed: true)
      |> delete(~p"/api/v3/me")
      |> assert_problem(403, :forbidden, [])

      refute Accounts.get_user!(user.id).scheduled_deletion
    end
  end
end
