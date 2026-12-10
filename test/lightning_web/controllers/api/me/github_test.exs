defmodule LightningWeb.API.Me.GithubTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts

  describe "disconnecting" do
    test "forgets the token and answers 204, even when GitHub can't be reached",
         %{conn: conn} do
      user =
        insert(:user,
          github_oauth_token: %{
            "access_token" => "gho_abc",
            "token_type" => "bearer"
          }
        )

      Mox.stub(Lightning.Tesla.Mock, :call, fn _env, _opts ->
        {:error, :econnrefused}
      end)

      conn
      |> session_conn(user)
      |> delete(~p"/api/me/github_connection")
      |> response(204)

      assert Accounts.get_user!(user.id).github_oauth_token == nil
    end

    test "only with a session token", %{conn: conn} do
      user = insert(:user, github_oauth_token: %{"access_token" => "gho_abc"})

      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(user)
      |> delete(~p"/api/me/github_connection")
      |> assert_problem(403, :forbidden, [])

      assert Accounts.get_user!(user.id).github_oauth_token
    end
  end
end
