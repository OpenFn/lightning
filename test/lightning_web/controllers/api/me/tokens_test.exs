defmodule LightningWeb.API.Me.TokensTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import LightningWeb.API.SpecHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    %{conn: put_req_header(conn, "accept", "application/json")}
  end

  defp personal_access_token(user, attrs \\ []) do
    build(:user_token, Keyword.put(attrs, :user, user))
    |> with_personal_access_token()
    |> insert()
  end

  defp masked(%{token: token}), do: "..." <> String.slice(token, -4, 4)

  defp single_page_links do
    url = "#{LightningWeb.Endpoint.url()}/api/me/tokens?page=1&page_size=10"
    %{"self" => url, "first" => url, "last" => url, "prev" => nil, "next" => nil}
  end

  defp tokens_page(conn, user, params) do
    conn
    |> session_conn(user)
    |> get(~p"/api/me/tokens", params)
    |> assert_spec_response(200)
  end

  defp ids(response), do: get_in(response, ["data", Access.all(), "id"])

  defp operator_token(user, value, inserted_at) do
    insert(:user_token,
      user: user,
      context: "api",
      token: value,
      inserted_at: inserted_at
    )
  end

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
        |> get(~p"/api/me/tokens")
        |> assert_spec_response(200)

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
               "meta" => %{
                 "total_entries" => 2,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => single_page_links()
             }
    end

    test "answers a personal token's owner, the token itself included and marked used",
         %{conn: conn} do
      user = insert(:user)
      token = Lightning.Accounts.generate_api_token(user)

      response =
        conn
        |> assign_bearer(token)
        |> get(~p"/api/me/tokens")
        |> assert_spec_response(200)

      assert [
               %{
                 "type" => "personal-access-tokens",
                 "attributes" => %{"token" => mask, "last_used_at" => used}
               }
             ] = response["data"]

      assert mask == "..." <> String.slice(token, -4, 4)
      assert {:ok, _, _} = DateTime.from_iso8601(used)
    end

    test "answers an empty list to a person with no tokens", %{conn: conn} do
      response =
        conn
        |> session_conn(insert(:user))
        |> get(~p"/api/me/tokens")
        |> assert_spec_response(200)

      assert response == %{
               "data" => [],
               "meta" => %{
                 "total_entries" => 0,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => single_page_links()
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
        |> get(~p"/api/me/tokens")

      assert conn
             |> assert_spec_response(200)
             |> get_in(["data", Access.all(), "id"]) ==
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
        |> get(~p"/api/me/tokens")
        |> assert_spec_response(200)
        |> get_in(["data", Access.all(), "id"])

      assert ids == [own.id]
    end

    test "shows nothing of a short token, such as one an operator chose",
         %{conn: conn} do
      user = insert(:user)

      chosen =
        insert(:user_token, user: user, context: "api", token: "short-tok")

      conn =
        conn
        |> session_conn(user)
        |> get(~p"/api/me/tokens")

      assert assert_spec_response(conn, 200)["data"] == [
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

    test "masks each token in a mixed list by its own length and ending",
         %{conn: conn} do
      user = insert(:user)
      long = String.duplicate("A", 196)

      stored = [
        {"a generated token",
         personal_access_token(user, inserted_at: ~U[2026-12-05 09:00:00Z]),
         :suffix},
        {"a long value an operator chose",
         operator_token(user, long <> "Wxyz", ~U[2026-12-04 09:00:00Z]),
         :suffix},
        {"a long value ending in padding",
         operator_token(user, long <> "Xk==", ~U[2026-12-03 09:00:00Z]), :none},
        {"a long value ending in bytes that aren't UTF-8",
         operator_token(
           user,
           long <> <<0xFF, 0xFE, 0xFD, 0xFC>>,
           ~U[2026-12-02 09:00:00Z]
         ), :none},
        {"a short value an operator chose",
         operator_token(user, "password", ~U[2026-12-01 09:00:00Z]), :none}
      ]

      conn = conn |> session_conn(user) |> get(~p"/api/me/tokens")

      masks =
        conn
        |> assert_spec_response(200)
        |> get_in(["data", Access.all(), "attributes", "token"])

      assert masks ==
               Enum.map(stored, fn
                 {_label, token, :suffix} -> masked(token)
                 {_label, _token, :none} -> "..."
               end)

      for {label, %{token: token}, _shown} <- stored do
        refute conn.resp_body =~ token, "#{label} was sent whole"
      end
    end

    test "never sends a token's whole value", %{conn: conn} do
      user = insert(:user)
      tokens = for _ <- 1..3, do: personal_access_token(user)

      body =
        conn
        |> session_conn(user)
        |> get(~p"/api/me/tokens")
        |> response(200)

      for %{token: token} <- tokens do
        refute body =~ token
        # Neither the header and claims nor the signature apart from its last
        # four characters.
        refute body =~ String.slice(token, 0..-5//1)
      end
    end
  end

  describe "paging" do
    test "pages newest first, the links and meta carrying the page and size",
         %{conn: conn} do
      user = insert(:user)

      tokens =
        for day <- 5..1//-1 do
          personal_access_token(user,
            inserted_at:
              DateTime.new!(Date.new!(2026, 12, day), ~T[09:00:00], "Etc/UTC")
          )
        end

      url =
        &"#{LightningWeb.Endpoint.url()}/api/me/tokens?page=#{&1}&page_size=2"

      second = tokens_page(conn, user, %{page: 2, page_size: 2})

      assert ids(second) == tokens |> Enum.slice(2, 2) |> Enum.map(& &1.id)

      assert second["meta"] == %{
               "total_entries" => 5,
               "total_pages" => 3,
               "page_number" => 2,
               "page_size" => 2
             }

      assert second["links"] == %{
               "self" => url.(2),
               "first" => url.(1),
               "last" => url.(3),
               "prev" => url.(1),
               "next" => url.(3)
             }
    end

    test "splits tokens made at the same moment the same way every time, none twice and none missed",
         %{conn: conn} do
      user = insert(:user)
      at = ~U[2026-12-01 09:00:00Z]
      tokens = for _ <- 1..7, do: personal_access_token(user, inserted_at: at)

      pages =
        for _attempt <- 1..3 do
          for page <- 1..3,
              do: conn |> tokens_page(user, %{page: page, page_size: 3}) |> ids()
        end

      assert pages |> Enum.uniq() |> length() == 1

      listed = pages |> hd() |> List.flatten()
      assert Enum.sort(listed) == tokens |> Enum.map(& &1.id) |> Enum.sort()
      assert listed == Enum.sort(listed, :desc)
    end

    test "counts only the caller's own personal access tokens", %{conn: conn} do
      user = insert(:user)
      own = for _ <- 1..3, do: personal_access_token(user)

      personal_access_token(insert(:user))

      for context <- ["session", "sudo_session", "auth"],
          do: insert(:user_token, user: user, context: context)

      response = tokens_page(conn, user, %{page_size: 2})

      assert response["meta"]["total_entries"] == 3
      assert response["meta"]["total_pages"] == 2

      rest = tokens_page(conn, user, %{page: 2, page_size: 2})

      assert Enum.sort(ids(response) ++ ids(rest)) ==
               own |> Enum.map(& &1.id) |> Enum.sort()
    end

    test "cuts a page size above 100 to 100", %{conn: conn} do
      user = insert(:user)
      personal_access_token(user)

      response = tokens_page(conn, user, %{page_size: 500})

      assert response["meta"]["page_size"] == 100
      assert response["links"]["self"] =~ "page_size=100"
    end

    test "ignores a page or page size below 1 or with no number", %{conn: conn} do
      user = insert(:user)
      personal_access_token(user)

      for params <- [
            %{page: 0, page_size: 0},
            %{page: -1, page_size: -5},
            %{page: "abc", page_size: "many"}
          ] do
        response = tokens_page(conn, user, params)

        assert {response["meta"]["page_number"], response["meta"]["page_size"]} ==
                 {1, 10},
               "#{inspect(params)} wasn't ignored"

        assert length(response["data"]) == 1
      end
    end

    test "answers the last page for a page past it", %{conn: conn} do
      user = insert(:user)
      token = personal_access_token(user)

      response = tokens_page(conn, user, %{page: 5})

      assert ids(response) == [token.id]

      assert response["meta"] == %{
               "total_entries" => 1,
               "total_pages" => 1,
               "page_number" => 1,
               "page_size" => 10
             }

      assert response["links"] == single_page_links()
    end
  end
end
