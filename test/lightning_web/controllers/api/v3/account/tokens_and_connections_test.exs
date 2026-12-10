defmodule LightningWeb.API.V3.Account.TokensAndConnectionsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts
  alias Lightning.Repo

  defp token_conn(token) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  describe "creating a personal access token" do
    test "a stepped-up session gets the whole token once, and it works" do
      user = insert(:user)

      conn =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> post(~p"/api/v3/me/tokens")

      assert %{
               "data" => %{
                 "type" => "personal-access-tokens",
                 "id" => id,
                 "attributes" => %{"token" => token, "last_used_at" => nil},
                 "links" => %{"self" => _self}
               }
             } = json_response(conn, 201)

      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert Accounts.get_user_by_api_token(token).id == user.id

      # Listed afterwards only masked.
      listed =
        token
        |> token_conn()
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)

      assert [%{"id" => ^id, "attributes" => %{"token" => masked}}] =
               listed["data"]

      refute masked == token
      assert String.starts_with?(masked, "...")
    end

    test "a session that hasn't stepped up, or a personal access token, makes none" do
      user = insert(:user)

      conn = build_conn() |> session_conn(user) |> post(~p"/api/v3/me/tokens")
      assert_problem(conn, 403, :step_up_required, [])

      pat = Accounts.generate_api_token(user)
      conn = pat |> token_conn() |> post(~p"/api/v3/me/tokens")
      assert_problem(conn, 403, :forbidden, [])

      assert length(Accounts.list_api_tokens(user)) == 1
    end
  end

  describe "deleting a personal access token" do
    test "revokes it at once; a token can revoke itself" do
      user = insert(:user)
      {token, entry} = Accounts.create_api_token(user)

      conn = token |> token_conn() |> delete(~p"/api/v3/me/tokens/#{entry.id}")
      assert response(conn, 204) == ""

      refute Accounts.get_user_by_api_token(token)

      conn = token |> token_conn() |> get(~p"/api/v3/me")
      assert conn.status == 401
    end

    test "someone else's or an unknown id is 404, and one that isn't a UUID 400" do
      user = insert(:user)
      other = insert(:user)
      {others, others_entry} = Accounts.create_api_token(other)
      conn = session_conn(build_conn(), user)

      for id <- [others_entry.id, Ecto.UUID.generate()] do
        conn
        |> delete(~p"/api/v3/me/tokens/#{id}")
        |> assert_problem(404, :not_found, [])
      end

      conn
      |> delete(~p"/api/v3/me/tokens/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])

      assert Accounts.get_user_by_api_token(others)
    end
  end

  describe "connecting GitHub" do
    test "the instance offers where to connect when GitHub is set up" do
      body =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> get(~p"/api/v3/instance")
        |> json_response(200)

      attributes = body["data"]["attributes"]

      if Lightning.VersionControl.github_enabled?() do
        assert attributes["github_sync"] == true

        assert "https://github.com/login/oauth/authorize?" <> query =
                 attributes["github_connect_url"]

        assert %{"client_id" => _id, "redirect_uri" => redirect} =
                 URI.decode_query(query)

        assert String.ends_with?(redirect, "/oauth/github/callback")
      else
        assert attributes["github_sync"] == false
        assert attributes["github_connect_url"] == nil
      end
    end
  end

  describe "disconnecting GitHub" do
    test "forgets the connection, and answers 204 when there was none" do
      user = insert(:user)

      conn =
        build_conn()
        |> session_conn(user)
        |> delete(~p"/api/v3/me/github_connection")

      assert response(conn, 204) == ""
      assert Repo.reload!(user).github_oauth_token == nil
    end

    test "takes only a session token" do
      user =
        insert(:user, github_oauth_token: %{"access_token" => "gho_secret"})

      conn =
        user
        |> Accounts.generate_api_token()
        |> token_conn()
        |> delete(~p"/api/v3/me/github_connection")

      assert_problem(conn, 403, :forbidden, [])
      assert Repo.reload!(user).github_oauth_token
    end
  end

  describe "deleting your own account" do
    test "disables it, revokes its sessions and tokens at once, and schedules the purge" do
      user = insert(:user)
      other_session = Accounts.generate_user_session_token(user)
      pat = Accounts.generate_api_token(user)

      conn =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> delete(~p"/api/v3/users/#{user.id}")

      assert response(conn, 204) == ""

      user = Repo.reload!(user)
      assert user.disabled
      assert user.scheduled_deletion
      refute Accounts.get_user_by_session_token(other_session)
      refute Accounts.get_user_by_api_token(pat)
    end

    test "a superuser is refused" do
      user = insert(:user, role: :superuser)

      conn =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> delete(~p"/api/v3/users/#{user.id}")

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "id",
          "code" => "not_allowed",
          "detail" => "a superuser can't delete their own account"
        }
      ])

      refute Repo.reload!(user).scheduled_deletion
    end

    test "needs a stepped-up session, on your own id" do
      user = insert(:user)
      other = insert(:user)

      conn =
        build_conn()
        |> session_conn(user)
        |> delete(~p"/api/v3/users/#{user.id}")

      assert_problem(conn, 403, :step_up_required, [])

      conn =
        build_conn()
        |> session_conn(user, access_confirmed: true)
        |> delete(~p"/api/v3/users/#{other.id}")

      assert_problem(conn, 403, :forbidden, [])

      conn =
        user
        |> Accounts.generate_api_token()
        |> token_conn()
        |> delete(~p"/api/v3/users/#{user.id}")

      assert_problem(conn, 403, :forbidden, [])

      refute Repo.reload!(user).scheduled_deletion
      refute Repo.reload!(other).scheduled_deletion
    end
  end
end
