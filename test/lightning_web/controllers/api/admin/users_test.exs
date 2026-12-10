defmodule LightningWeb.API.Admin.UsersTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import LightningWeb.ApiUsersHelpers
  import Lightning.ServiceAccountHelpers, only: [with_scopes: 3]

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Auditing.Audit
  alias Lightning.Repo

  import Ecto.Query
  import Swoosh.TestAssertions

  setup %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(superuser)

    %{conn: conn, superuser: superuser}
  end

  describe "ADMIN-01 list and search users" do
    test "a superuser lists users and searches names, emails and roles", %{
      conn: conn
    } do
      insert(:user, first_name: "Ada", last_name: "Lovelace", email: "ada@x.org")
      insert(:user, first_name: "Grace", last_name: "Hopper", email: "gh@x.org")

      conn1 = get(conn, ~p"/api/users?q=LOVE")
      assert %{"data" => [entry], "links" => links} = json_response(conn1, 200)
      assert entry["attributes"]["email"] == "ada@x.org"
      assert links["self"] =~ "q=LOVE"

      conn2 = get(conn, ~p"/api/users?q=superuser")

      roles =
        for e <- json_response(conn2, 200)["data"], do: e["attributes"]["role"]

      assert roles != [] and Enum.all?(roles, &(&1 == "superuser"))

      conn3 = get(conn, ~p"/api/users?q=%25")
      assert json_response(conn3, 200)["data"] == []

      conn4 = get(conn, ~p"/api/users")
      assert length(json_response(conn4, 200)["data"]) >= 3
    end

    test "each user carries their support flag, disabled and scheduled deletion",
         %{conn: conn} do
      user = insert(:user, support_user: true)

      assert %{"data" => %{"attributes" => attributes}} =
               conn |> get(~p"/api/users/#{user.id}") |> json_response(200)

      assert %{
               "support_user" => true,
               "disabled" => false,
               "scheduled_deletion" => nil
             } = attributes
    end

    test "a q that isn't a string answers 400", %{conn: conn} do
      conn = get(conn, "/api/users?q[]=a")
      body = assert_problem(conn, 400, :invalid_parameter)
      assert [%{"parameter" => "q"}] = body["errors"]
    end

    test "the service account may list with users:read" do
      %{conn: sa_conn, account: account} =
        json_conn_with_service_account(%{conn: build_conn()})

      conn = with_scopes(sa_conn, account, ["users:read"])

      assert %{"data" => _} =
               conn |> get(~p"/api/users?q=a") |> json_response(200)
    end

    test "a person who isn't a superuser is refused" do
      person = insert(:user)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> assign_bearer(person)
        |> get(~p"/api/users")

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "ADMIN-02 create a user" do
    test "a superuser creates a user, audited with them as actor", %{
      conn: conn,
      superuser: superuser
    } do
      conn =
        post(conn, ~p"/api/users", %{
          email: "new@example.com",
          password: password(),
          first_name: "New",
          last_name: "Person"
        })

      assert %{"data" => %{"id" => id}} = json_response(conn, 201)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^id and a.event == "created" and
                     a.actor_id == ^superuser.id
             )

      assert_no_email_sent()
    end
  end

  describe "ADMIN-03 edit a user" do
    test "a superuser changes a user's role and support flag", %{conn: conn} do
      user = insert(:user)

      conn =
        patch(conn, ~p"/api/users/#{user.id}", %{
          role: "superuser",
          support_user: true
        })

      assert %{
               "data" => %{
                 "attributes" => %{"role" => "superuser", "support_user" => true}
               }
             } = json_response(conn, 200)

      assert %User{role: :superuser, support_user: true} =
               Accounts.get_user(user.id)
    end

    test "the service account with users:write changes the support flag" do
      %{conn: conn, account: account} =
        json_conn_with_service_account(%{conn: build_conn()})

      user = insert(:user)

      conn =
        conn
        |> with_scopes(account, ["users:write"])
        |> patch(~p"/api/users/#{user.id}", %{support_user: true})

      assert %{"data" => %{"attributes" => %{"support_user" => true}}} =
               json_response(conn, 200)
    end
  end

  describe "ADMIN-04 delete a user" do
    test "schedules deletion, disables, revokes tokens and emails at once", %{
      conn: conn,
      superuser: superuser
    } do
      user = insert(:user)
      Accounts.generate_api_token(user)

      conn1 = delete(conn, ~p"/api/users/#{user.id}")
      assert response(conn1, 204) == ""

      user = Accounts.get_user(user.id)
      assert %User{disabled: true, scheduled_deletion: %DateTime{}} = user

      assert Repo.all(
               from t in Lightning.Accounts.UserToken,
                 where: t.user_id == ^user.id
             ) == []

      assert_email_sent(fn email ->
        assert [{_, address}] = email.to
        address == user.email
      end)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^user.id and a.event == "updated" and
                     a.actor_id == ^superuser.id
             )

      conn2 = delete(conn, ~p"/api/users/#{user.id}")
      assert_problem(conn2, 409, :scheduled_for_deletion, [])
    end

    test "a superuser can't be deleted", %{conn: conn} do
      other = insert(:user, role: :superuser)
      conn = delete(conn, ~p"/api/users/#{other.id}")

      body = assert_problem(conn, 422, :invalid)
      assert [%{"path" => "id", "code" => "not_allowed"}] = body["errors"]

      assert %User{scheduled_deletion: nil} = Accounts.get_user(other.id)
    end

    test "a deletion can be cancelled; a user not scheduled answers 404", %{
      conn: conn
    } do
      user = insert(:user)
      assert conn |> delete(~p"/api/users/#{user.id}") |> response(204)

      conn1 = delete(conn, ~p"/api/users/#{user.id}/scheduled_deletion")

      assert %{
               "data" => %{
                 "attributes" => %{
                   "disabled" => false,
                   "scheduled_deletion" => nil
                 }
               }
             } = json_response(conn1, 200)

      conn2 = delete(conn, ~p"/api/users/#{user.id}/scheduled_deletion")
      assert_problem(conn2, 404, :not_found, [])
    end

    test "unknown and malformed ids", %{conn: conn} do
      assert_problem(
        delete(conn, ~p"/api/users/#{Ecto.UUID.generate()}"),
        404,
        :not_found,
        []
      )

      body =
        assert_problem(delete(conn, "/api/users/nope"), 400, :invalid_parameter)

      assert [%{"path" => "id"}] = body["errors"]
    end

    test "a service account without users:write is refused" do
      %{conn: conn, account: account} =
        json_conn_with_service_account(%{conn: build_conn()})

      user = insert(:user)

      conn =
        conn
        |> with_scopes(account, ["users:read"])
        |> delete(~p"/api/users/#{user.id}")

      assert_problem(conn, 403, :insufficient_scope)
    end
  end
end
