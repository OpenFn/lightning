defmodule LightningWeb.API.Me.NamesAndPreferencesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts

  setup do
    %{user: insert(:user, first_name: "Ada", last_name: "Lovelace")}
  end

  describe "changing your name" do
    test "with a personal access token, answers 200 and records an audit event with you as actor",
         %{conn: conn, user: user} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(user)
        |> patch(~p"/api/users/#{user.id}", %{
          first_name: "Grace",
          last_name: "Hopper"
        })

      assert %{
               "data" => %{
                 "attributes" => %{
                   "first_name" => "Grace",
                   "last_name" => "Hopper"
                 }
               }
             } =
               json_response(conn, 200)

      assert %{first_name: "Grace", last_name: "Hopper"} =
               Accounts.get_user!(user.id)

      assert %{entries: [audit]} = Lightning.Auditing.list_all()
      assert %{item_type: "user", event: "updated", actor_type: :user} = audit
      assert audit.item_id == user.id
      assert audit.actor_id == user.id
    end

    test "with a session token, keeps the session", %{conn: conn, user: user} do
      conn = session_conn(conn, user)
      token = get_session(conn, :user_token)

      conn
      |> patch(~p"/api/users/#{user.id}", %{first_name: "Grace"})
      |> json_response(200)

      assert Accounts.get_user_by_session_token(token)
    end

    test "refuses another person's id before looking it up", %{
      conn: conn,
      user: user
    } do
      other = insert(:user)
      conn = session_conn(conn, user)

      for id <- [other.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> patch(~p"/api/users/#{id}", %{first_name: "X"})
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "refuses keys a person may not change, and a blank name", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> session_conn(user)
        |> patch(~p"/api/users/#{user.id}", %{role: "superuser", first_name: ""})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/role",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/first_name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert Accounts.get_user!(user.id).role == :user
    end
  end

  describe "stale writes" do
    test "an account another request deletes mid-update answers 409 concurrent_edit",
         %{conn: conn, user: user} do
      conn = session_conn(conn, user)

      Lightning.RaceHelpers.after_first_query("users", user.id, fn id ->
        Lightning.Repo.query!("DELETE FROM users WHERE id = $1", [id])
      end)

      conn
      |> patch(~p"/api/users/#{user.id}", %{first_name: "Grace"})
      |> assert_problem(409, :concurrent_edit, [])

      refute Lightning.Repo.reload(user)
    end
  end

  describe "experimental features" do
    test "turning them on is read back on GET /api/me", %{conn: conn, user: user} do
      conn = session_conn(conn, user)

      conn
      |> patch(~p"/api/users/#{user.id}", %{experimental_features: true})
      |> json_response(200)

      assert Accounts.experimental_features_enabled?(Accounts.get_user!(user.id))

      assert %{"data" => %{"attributes" => %{"experimental_features" => true}}} =
               conn |> get(~p"/api/me") |> json_response(200)
    end

    test "with a personal access token too, and only a boolean", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(user)

      conn
      |> patch(~p"/api/users/#{user.id}", %{experimental_features: "yes"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/experimental_features",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])

      conn
      |> patch(~p"/api/users/#{user.id}", %{experimental_features: true})
      |> json_response(200)

      assert Accounts.experimental_features_enabled?(Accounts.get_user!(user.id))
    end
  end

  describe "reading your account" do
    test "a session token sees the account page's fields", %{
      conn: conn,
      user: user
    } do
      body = conn |> session_conn(user) |> get(~p"/api/me") |> json_response(200)

      assert %{
               "data" => %{
                 "type" => "users",
                 "id" => id,
                 "attributes" => %{
                   "email" => _,
                   "mfa_enabled" => false,
                   "has_password" => true,
                   "experimental_features" => false,
                   "pending_email" => nil,
                   "github" => %{"connected" => false, "expires_at" => nil}
                 }
               }
             } = body

      assert id == user.id
    end

    test "a personal access token sees only the user", %{conn: conn, user: user} do
      body =
        conn
        |> put_req_header("accept", "application/json")
        |> assign_bearer(user)
        |> get(~p"/api/me")
        |> json_response(200)

      assert Map.keys(body["data"]["attributes"]) |> Enum.sort() ==
               ~w(email first_name last_name role)
    end

    test "the service account is refused", %{conn: conn} do
      {conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(
          put_req_header(conn, "accept", "application/json"),
          ["users:read", "users:write"]
        )

      conn |> get(~p"/api/me") |> assert_problem(403, :forbidden, [])
    end
  end
end
