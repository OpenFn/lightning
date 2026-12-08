defmodule LightningWeb.API.V3.Me.TokensTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  setup %{conn: conn} do
    %{conn: put_req_header(conn, "accept", "application/json")}
  end

  defp personal_access_token(user, attrs \\ []) do
    build(:user_token, Keyword.put(attrs, :user, user))
    |> with_personal_access_token()
    |> insert()
  end

  defp masked(%{token: token}), do: "..." <> String.slice(token, -10, 10)

  describe "listing" do
    test "answers the caller's tokens newest first, each masked, signed in to Lightning's own app",
         %{conn: conn} do
      user = insert(:user)

      older =
        personal_access_token(user,
          inserted_at: ~U[2026-11-01 09:00:00Z],
          last_used_at: ~U[2026-11-20 10:30:00.000000Z]
        )

      newer = personal_access_token(user, inserted_at: ~U[2026-12-01 09:00:00Z])

      response =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)

      assert response == %{
               "data" => [
                 %{
                   "type" => "personal-access-tokens",
                   "id" => newer.id,
                   "attributes" => %{
                     "token" => masked(newer),
                     "inserted_at" => "2026-12-01T09:00:00Z",
                     "last_used_at" => nil
                   }
                 },
                 %{
                   "type" => "personal-access-tokens",
                   "id" => older.id,
                   "attributes" => %{
                     "token" => masked(older),
                     "inserted_at" => "2026-11-01T09:00:00Z",
                     "last_used_at" => "2026-11-20T10:30:00.000000Z"
                   }
                 }
               ],
               "links" => %{
                 "self" => "#{LightningWeb.Endpoint.url()}/api/v3/me/tokens"
               }
             }
    end

    test "answers a personal token's owner, the token itself included and marked used",
         %{conn: conn} do
      user = insert(:user)
      token = Lightning.Accounts.generate_api_token(user)

      response =
        conn
        |> assign_bearer(token)
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)

      assert [
               %{
                 "type" => "personal-access-tokens",
                 "attributes" => %{"token" => mask, "last_used_at" => used}
               }
             ] = response["data"]

      assert mask == "..." <> String.slice(token, -10, 10)
      assert {:ok, _, _} = DateTime.from_iso8601(used)
    end

    test "answers an empty list to a person with no tokens", %{conn: conn} do
      response =
        conn
        |> session_conn(insert(:user))
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)

      assert response == %{
               "data" => [],
               "links" => %{
                 "self" => "#{LightningWeb.Endpoint.url()}/api/v3/me/tokens"
               }
             }
    end

    test "lists only the caller's own tokens, never another person's", %{
      conn: conn
    } do
      user = insert(:user)
      own = personal_access_token(user)
      other = personal_access_token(insert(:user))

      conn =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/tokens")

      assert conn |> json_response(200) |> get_in(["data", Access.all(), "id"]) ==
               [own.id]

      refute conn.resp_body =~ other.id
      refute conn.resp_body =~ masked(other)
    end

    test "lists only personal access tokens, not the caller's sessions, sign-in or email tokens",
         %{conn: conn} do
      user = insert(:user)
      own = personal_access_token(user)

      for context <- [
            "session",
            "sudo_session",
            "auth",
            "confirm",
            "reset_password",
            "change:#{user.email}"
          ] do
        insert(:user_token, user: user, context: context)
      end

      ids =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/tokens")
        |> json_response(200)
        |> get_in(["data", Access.all(), "id"])

      assert ids == [own.id]
    end

    test "shows nothing of a token Lightning didn't sign, such as one an operator chose",
         %{conn: conn} do
      user = insert(:user)

      chosen =
        insert(:user_token, user: user, context: "api", token: "short-tok")

      conn =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/tokens")

      assert json_response(conn, 200)["data"] == [
               %{
                 "type" => "personal-access-tokens",
                 "id" => chosen.id,
                 "attributes" => %{
                   "token" => "...",
                   "inserted_at" => DateTime.to_iso8601(chosen.inserted_at),
                   "last_used_at" => nil
                 }
               }
             ]

      refute conn.resp_body =~ "short-tok"
    end

    test "never sends a token's whole value", %{conn: conn} do
      user = insert(:user)
      tokens = for _ <- 1..3, do: personal_access_token(user)

      body =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me/tokens")
        |> response(200)

      for %{token: token} <- tokens do
        refute body =~ token
        # Neither the header and claims nor the signature apart from its last
        # ten characters.
        refute body =~ String.slice(token, 0..-11//1)
      end
    end
  end
end
