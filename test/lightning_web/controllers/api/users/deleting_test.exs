defmodule LightningWeb.API.UsersDeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import LightningWeb.ApiUsersHelpers
  import Lightning.ServiceAccountHelpers, only: [with_scopes: 3]
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Auditing.Audit

  setup :json_conn_with_service_account

  describe "DELETE /api/users/:id" do
    setup %{conn: conn, account: account} do
      %{conn: with_scopes(conn, account, ["users:write"]), user: insert(:user)}
    end

    test "schedules the deletion, locks the user out, revokes their tokens, emails them and audits it",
         %{conn: conn, user: user, account: account} do
      token = Accounts.generate_api_token(user)
      session = Accounts.generate_user_session_token(user)

      conn = delete(conn, ~p"/api/users/#{user.id}")

      assert response(conn, 204) == ""

      assert %User{disabled: true, scheduled_deletion: %DateTime{}} =
               Accounts.get_user(user.id)

      refute Accounts.get_user_by_api_token(token)
      refute Accounts.get_user_by_session_token(session)

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == user.email
      end)

      assert %Audit{actor_id: actor_id, event: "updated"} =
               Repo.get_by(Audit, item_id: user.id, item_type: "user")

      assert actor_id == account.uuid
    end

    test "a superuser can't be deleted: 422 with a not_allowed entry at path id",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)

      conn = delete(conn, ~p"/api/users/#{superuser.id}")

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "id",
          "code" => "not_allowed",
          "detail" => "a superuser can't be deleted"
        }
      ])

      assert %User{scheduled_deletion: nil, disabled: false} =
               Accounts.get_user(superuser.id)
    end

    test "a user already scheduled answers 409 scheduled_for_deletion", %{
      conn: conn
    } do
      user =
        insert(:user,
          disabled: true,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      conn = delete(conn, ~p"/api/users/#{user.id}")
      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end

    test "an unknown id is 404 and a malformed one 400", %{conn: conn} do
      assert_problem(
        delete(conn, ~p"/api/users/#{Ecto.UUID.generate()}"),
        404,
        :not_found,
        []
      )

      assert_problem(
        delete(conn, ~p"/api/users/nope"),
        400,
        :invalid_parameter,
        [
          %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
        ]
      )
    end

    test "a token without users:write is refused with insufficient_scope", %{
      conn: conn,
      account: account,
      user: user
    } do
      conn =
        conn
        |> with_scopes(account, ["users:read"])
        |> delete(~p"/api/users/#{user.id}")

      assert_problem(conn, 403, :insufficient_scope, [])
      assert %User{scheduled_deletion: nil} = Accounts.get_user(user.id)
    end

    test "a person's token, a superuser's included, is forbidden", %{
      conn: conn,
      user: user
    } do
      for caller <- [insert(:user), insert(:user, role: :superuser)] do
        conn =
          conn
          |> assign_bearer(Accounts.generate_api_token(caller))
          |> delete(~p"/api/users/#{user.id}")

        assert_problem(conn, 403, :forbidden, [])
      end
    end
  end

  describe "DELETE /api/users/:id/scheduled_deletion" do
    setup %{conn: conn, account: account} do
      %{conn: with_scopes(conn, account, ["users:write"])}
    end

    test "cancels the deletion, re-enables the user and answers 200 with them",
         %{conn: conn} do
      user =
        insert(:user,
          disabled: true,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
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

      conn = delete(conn, ~p"/api/users/#{user.id}/scheduled_deletion")
      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "PATCH /api/users/:id with support_user (ADMIN-03)" do
    test "sets the support-user flag and the instance role together", %{
      conn: conn,
      account: account
    } do
      user = insert(:user)

      conn =
        conn
        |> with_scopes(account, ["users:write"])
        |> patch(~p"/api/users/#{user.id}", %{
          support_user: true,
          role: "superuser"
        })

      assert %{
               "data" => %{
                 "attributes" => %{"support_user" => true, "role" => "superuser"}
               }
             } = json_response(conn, 200)

      assert %User{support_user: true, role: :superuser} =
               Accounts.get_user(user.id)
    end
  end
end
