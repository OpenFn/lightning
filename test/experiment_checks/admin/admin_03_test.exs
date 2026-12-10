Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin03Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-03: Superuser can edit a user. Over the API: PATCH /api/users/:id
  # with a service account holding users:write.

  @tag story: "ADMIN-03", story_line: "story"
  test "ADMIN-03 story an administrator edits a user's names" do
    user = insert(:user, first_name: "Old", last_name: "Name")
    conn = service_account_conn(["users:write"])

    resp =
      patch(conn, "/api/users/#{user.id}", %{
        "first_name" => "New",
        "last_name" => "Surname"
      })

    assert %{"data" => data} = json_response(resp, 200)
    assert data["id"] == user.id
    assert data["attributes"]["first_name"] == "New"
    assert data["attributes"]["last_name"] == "Surname"
    assert data["attributes"]["email"] == user.email

    reloaded = reload(user)
    assert reloaded.first_name == "New"
    assert reloaded.last_name == "Surname"
  end

  @tag story: "ADMIN-03", story_line: "req:1"
  test "ADMIN-03 req:1 the edit includes the instance role and support-user flag" do
    user = insert(:user, role: :user, support_user: false)
    conn = service_account_conn(["users:write"])

    resp =
      patch(conn, "/api/users/#{user.id}", %{
        "role" => "superuser",
        "support_user" => true
      })

    assert %{"data" => data} = json_response(resp, 200)
    assert data["attributes"]["role"] == "superuser"
    assert data["attributes"]["support_user"] == true

    reloaded = reload(user)
    assert reloaded.role == :superuser
    assert reloaded.support_user == true
  end

  @tag story: "ADMIN-03", story_line: "scen:actor.service_account"
  test "ADMIN-03 scen:actor.service_account the service account changes a user's role" do
    user = insert(:user, role: :superuser)
    conn = service_account_conn(["users:write"])

    resp = patch(conn, "/api/users/#{user.id}", %{"role" => "user"})

    assert %{"data" => data} = json_response(resp, 200)
    assert data["attributes"]["role"] == "user"
    assert reload(user).role == :user
  end

  @tag story: "ADMIN-03", story_line: "cross:auth.missing_grant"
  test "ADMIN-03 cross:auth.missing_grant a token without users:write is refused" do
    user = insert(:user, first_name: "Kept")
    conn = service_account_conn(["users:read"])

    resp = patch(conn, "/api/users/#{user.id}", %{"first_name" => "Changed"})

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "users:write"
    assert reload(user).first_name == "Kept"
  end
end
