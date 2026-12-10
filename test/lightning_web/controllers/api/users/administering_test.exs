defmodule LightningWeb.API.Users.AdministeringTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import LightningWeb.ApiUsersHelpers
  import Lightning.ServiceAccountHelpers, only: [with_scopes: 3]
  import Lightning.RaceHelpers
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Repo

  setup %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(Accounts.generate_api_token(superuser))

    %{conn: conn, superuser: superuser}
  end

  describe "a superuser listing and searching users" do
    test "lists every user with their admin fields", %{
      conn: conn,
      superuser: superuser
    } do
      scheduled =
        insert(:user,
          email: "gone@example.com",
          disabled: true,
          scheduled_deletion: ~U[2030-01-01 00:00:00Z],
          support_user: true
        )

      %{"data" => data} = conn |> get(~p"/api/users") |> json_response(200)

      ids = Enum.map(data, & &1["id"])
      assert superuser.id in ids and scheduled.id in ids

      assert %{
               "email" => "gone@example.com",
               "support_user" => true,
               "disabled" => true,
               "scheduled_deletion" => "2030-01-01T00:00:00Z"
             } = Enum.find(data, &(&1["id"] == scheduled.id))["attributes"]
    end

    test "q matches any part of a name, email or role, in any case", %{
      conn: conn
    } do
      ada = insert(:user, first_name: "Ada", last_name: "Lovelace")
      grace = insert(:user, first_name: "Grace", email: "hopper@navy.example")
      _other = insert(:user, first_name: "Linus", last_name: "Torvalds")

      for {q, expected} <- [
            {"LOVE", [ada.id]},
            {"navy", [grace.id]},
            {"superuser", Enum.map(superusers(), & &1.id)},
            {"%", []}
          ] do
        body = conn |> get(~p"/api/users?q=#{q}") |> json_response(200)

        assert Enum.sort(Enum.map(body["data"], & &1["id"])) ==
                 Enum.sort(expected),
               "q=#{q}"

        assert body["links"]["self"] =~ "q=#{URI.encode_www_form(q)}"
      end
    end
  end

  describe "a superuser creating and editing users" do
    test "creates a user", %{conn: conn} do
      conn =
        post(conn, ~p"/api/users", %{
          email: "new@example.com",
          password: password(),
          first_name: "New",
          last_name: "Person"
        })

      assert %{"data" => %{"attributes" => %{"email" => "new@example.com"}}} =
               json_response(conn, 201)

      assert_no_email_sent()
    end

    test "sets the instance role and support-user flag", %{conn: conn} do
      user = insert(:user)

      conn =
        patch(conn, ~p"/api/users/#{user.id}", %{
          role: "superuser",
          support_user: true
        })

      assert %{
               "data" => %{
                 "attributes" => %{
                   "role" => "superuser",
                   "support_user" => true,
                   "disabled" => false
                 }
               }
             } = json_response(conn, 200)

      assert %User{role: :superuser, support_user: true} =
               Accounts.get_user(user.id)
    end
  end

  describe "a superuser deleting a user" do
    test "schedules the deletion, locks the user out and emails them at once",
         %{conn: conn, superuser: superuser} do
      user = insert(:user)
      token = Accounts.generate_api_token(user)

      conn = delete(conn, ~p"/api/users/#{user.id}")

      assert response(conn, 204) == ""

      assert %User{disabled: true, scheduled_deletion: %DateTime{}} =
               Accounts.get_user(user.id)

      refute Accounts.get_user_by_api_token(token)

      assert_email_sent(fn email ->
        [{_, address}] = email.to
        address == user.email
      end)

      assert [event] =
               Lightning.Auditing.list_all().entries
               |> Enum.filter(&(&1.item_id == user.id))

      assert event.event == "updated"
      assert event.actor_id == superuser.id
    end

    test "a superuser can't be deleted", %{conn: conn} do
      other = insert(:user, role: :superuser)

      conn
      |> delete(~p"/api/users/#{other.id}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "id",
          "code" => "not_allowed",
          "detail" => "is a superuser, who can't be deleted"
        }
      ])

      assert %User{scheduled_deletion: nil, disabled: false} =
               Accounts.get_user(other.id)
    end

    test "a user already scheduled answers 409 scheduled_for_deletion", %{
      conn: conn
    } do
      user = insert(:user, scheduled_deletion: ~U[2030-01-01 00:00:00Z])

      conn
      |> delete(~p"/api/users/#{user.id}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "an unknown id is 404 and a malformed one 400", %{conn: conn} do
      conn
      |> delete(~p"/api/users/#{Ecto.UUID.generate()}")
      |> assert_problem(404, :not_found, [])

      conn
      |> delete(~p"/api/users/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "a user another request deletes mid-write answers 409 concurrent_edit",
         %{conn: conn} do
      user = insert(:user)

      after_first_query("users", user.id, fn id ->
        Repo.query!("DELETE FROM users WHERE id = $1", [id])
      end)

      conn
      |> delete(~p"/api/users/#{user.id}")
      |> assert_problem(409, :concurrent_edit, [])

      refute Accounts.get_user(user.id)
    end
  end

  describe "a superuser cancelling a user's deletion" do
    test "re-enables the user and answers 200 with them", %{conn: conn} do
      user =
        insert(:user,
          disabled: true,
          scheduled_deletion: ~U[2030-01-01 00:00:00Z]
        )

      conn = delete(conn, ~p"/api/users/#{user.id}/scheduled_deletion")

      assert %{
               "data" => %{
                 "id" => id,
                 "attributes" => %{
                   "disabled" => false,
                   "scheduled_deletion" => nil
                 }
               }
             } = json_response(conn, 200)

      assert id == user.id

      assert %User{disabled: false, scheduled_deletion: nil} =
               Accounts.get_user(user.id)
    end

    test "a user who isn't scheduled answers 404", %{conn: conn} do
      user = insert(:user)

      conn
      |> delete(~p"/api/users/#{user.id}/scheduled_deletion")
      |> assert_problem(404, :not_found, [])
    end
  end

  defp superusers do
    import Ecto.Query
    Repo.all(from u in User, where: u.role == :superuser)
  end

  describe "the service account" do
    setup :json_conn_with_service_account

    test "may delete with users:write, and is refused without it", %{
      conn: conn,
      account: account
    } do
      user = insert(:user)

      conn
      |> with_scopes(account, ["users:read"])
      |> delete(~p"/api/users/#{user.id}")
      |> assert_problem(403, :insufficient_scope, [])

      assert conn
             |> with_scopes(account, ["users:write"])
             |> delete(~p"/api/users/#{user.id}")
             |> response(204)
    end
  end
end
