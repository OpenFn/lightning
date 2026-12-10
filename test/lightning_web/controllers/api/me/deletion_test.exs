defmodule LightningWeb.API.Me.DeletionTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts

  test "disables the account and revokes its sessions and tokens at once", %{
    conn: conn
  } do
    user = insert(:user)
    pat = Accounts.generate_api_token(user)
    other_session = Accounts.generate_user_session_token(user)

    conn
    |> session_conn(user, access_confirmed: true)
    |> delete(~p"/api/users/#{user.id}")
    |> response(204)

    user = Accounts.get_user!(user.id)
    assert user.disabled
    assert %DateTime{} = user.scheduled_deletion
    refute Accounts.get_user_by_api_token(pat)
    refute Accounts.get_user_by_session_token(other_session)
    assert Accounts.list_api_tokens(user) == []
  end

  test "needs a stepped-up session token", %{conn: conn} do
    user = insert(:user)

    conn
    |> session_conn(user)
    |> delete(~p"/api/users/#{user.id}")
    |> assert_problem(403, :step_up_required, [])

    conn
    |> put_req_header("accept", "application/json")
    |> assign_bearer(user)
    |> delete(~p"/api/users/#{user.id}")
    |> assert_problem(403, :forbidden, [])

    refute Accounts.get_user!(user.id).scheduled_deletion
  end

  test "a superuser is refused", %{conn: conn} do
    user = insert(:user, role: :superuser)

    conn
    |> session_conn(user, access_confirmed: true)
    |> delete(~p"/api/users/#{user.id}")
    |> assert_problem(422, :invalid, [
      %{
        "path" => "id",
        "code" => "not_allowed",
        "detail" => "a superuser can't be deleted"
      }
    ])

    refute Accounts.get_user!(user.id).scheduled_deletion
  end

  test "someone else's account is refused", %{conn: conn} do
    user = insert(:user)
    other = insert(:user)

    conn
    |> session_conn(user, access_confirmed: true)
    |> delete(~p"/api/users/#{other.id}")
    |> assert_problem(403, :forbidden, [])

    refute Accounts.get_user!(other.id).scheduled_deletion
  end
end
