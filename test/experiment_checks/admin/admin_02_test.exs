Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin02Test do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ExperimentChecks.Admin.Helpers

  alias Lightning.Accounts.User
  alias Lightning.Repo

  # ADMIN-02: Superuser can create a user. Over the API: POST /api/users with
  # a service account holding users:write.

  defp new_user_body(email, extra \\ %{}) do
    Map.merge(
      %{
        "email" => email,
        "password" => "a long enough password",
        "first_name" => "Ada",
        "last_name" => "Lovelace"
      },
      extra
    )
  end

  @tag story: "ADMIN-02", story_line: "story"
  test "ADMIN-02 story an administrator creates a user" do
    conn = service_account_conn(["users:write"])
    resp = post(conn, "/api/users", new_user_body("created.user@example.com"))

    assert %{"data" => data} = json_response(resp, 201)
    assert data["type"] == "users"
    assert data["attributes"]["email"] == "created.user@example.com"
    assert data["attributes"]["first_name"] == "Ada"
    assert data["attributes"]["last_name"] == "Lovelace"
    assert data["attributes"]["role"] == "user"

    user = Repo.get_by!(User, email: "created.user@example.com")
    assert user.id == data["id"]
    assert user.role == :user
  end

  @tag story: "ADMIN-02", story_line: "scen:actor.service_account"
  test "ADMIN-02 scen:actor.service_account the service account creates a superuser" do
    conn = service_account_conn(["users:write"])

    resp =
      post(
        conn,
        "/api/users",
        new_user_body("new.superuser@example.com", %{
          "role" => "superuser",
          "confirmed" => true
        })
      )

    assert %{"data" => data} = json_response(resp, 201)
    assert data["attributes"]["role"] == "superuser"

    user = Repo.get_by!(User, email: "new.superuser@example.com")
    assert user.role == :superuser
    refute is_nil(user.confirmed_at)
  end

  @tag story: "ADMIN-02", story_line: "cross:auth.missing_grant"
  test "ADMIN-02 cross:auth.missing_grant a token without users:write is refused" do
    conn = service_account_conn(["users:read"])
    resp = post(conn, "/api/users", new_user_body("refused.user@example.com"))

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "users:write"
    refute Repo.get_by(User, email: "refused.user@example.com")
  end
end
