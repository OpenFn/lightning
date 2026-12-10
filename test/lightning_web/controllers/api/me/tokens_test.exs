defmodule LightningWeb.API.Me.TokensTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts

  setup do
    %{user: insert(:user)}
  end

  describe "creating" do
    test "shows the whole token once, and the list only masks it", %{
      conn: conn,
      user: user
    } do
      conn = session_conn(conn, user, access_confirmed: true)

      %{"data" => %{"id" => id, "token" => whole}} =
        conn |> post(~p"/api/me/tokens") |> json_response(201)

      assert Accounts.get_user_by_api_token(whole).id == user.id

      assert %{"data" => [%{"id" => ^id, "token" => masked}]} =
               conn |> get(~p"/api/me/tokens") |> json_response(200)

      refute masked == whole

      assert masked ==
               String.slice(whole, 0, 5) <> "…" <> String.slice(whole, -5, 5)
    end

    test "needs a stepped-up session token", %{conn: conn, user: user} do
      conn
      |> session_conn(user)
      |> post(~p"/api/me/tokens")
      |> assert_problem(403, :step_up_required, [])

      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(user)
      |> post(~p"/api/me/tokens")
      |> assert_problem(403, :forbidden, [])

      assert length(Accounts.list_api_tokens(user)) == 1
    end
  end

  describe "deleting" do
    test "the deleted token stops working at once, even when it deletes itself",
         %{conn: conn, user: user} do
      token = Accounts.generate_api_token(user)
      [%{id: id}] = Accounts.list_api_tokens(user)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(token)

      conn |> delete(~p"/api/me/tokens/#{id}") |> response(204)

      conn |> get(~p"/api/me") |> assert_problem(401, :invalid_token)
    end

    test "someone else's token, or none, is not found", %{conn: conn, user: user} do
      other = insert(:user)
      Accounts.generate_api_token(other)
      [%{id: theirs}] = Accounts.list_api_tokens(other)
      conn = session_conn(conn, user)

      for id <- [theirs, Ecto.UUID.generate()] do
        conn
        |> delete(~p"/api/me/tokens/#{id}")
        |> assert_problem(404, :not_found, [])
      end

      conn
      |> delete(~p"/api/me/tokens/nope")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])

      assert [_] = Accounts.list_api_tokens(other)
    end
  end
end
