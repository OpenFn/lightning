Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin01Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-01: Superuser can list and search users.
  # Over the API, users are managed by the service account (GET /api/users,
  # users:read). A personal access token, a superuser's included, is refused.

  @tag story: "ADMIN-01", story_line: "story"
  test "ADMIN-01 story an administrator searches users by email" do
    target = insert(:user, email: "searched.person@example.com")
    insert(:user, email: "someone.else@example.com")

    conn = service_account_conn(["users:read"])
    resp = get(conn, "/api/users?email=SEARCHED.person@example.com")

    assert %{"data" => [entry], "links" => %{"self" => _}} =
             json_response(resp, 200)

    assert entry["type"] == "users"
    assert entry["id"] == target.id
    assert entry["attributes"]["email"] == "searched.person@example.com"
    assert entry["attributes"]["first_name"] == target.first_name
    assert entry["attributes"]["last_name"] == target.last_name
  end

  @tag story: "ADMIN-01", story_line: "scen:actor.service_account"
  test "ADMIN-01 scen:actor.service_account the service account lists users" do
    a = insert(:user)
    b = insert(:user, role: :superuser)

    conn = service_account_conn(["users:read"])
    resp = get(conn, "/api/users?page_size=100")

    assert %{"data" => data, "links" => links} = json_response(resp, 200)
    ids = Enum.map(data, & &1["id"])
    assert a.id in ids
    assert b.id in ids

    roles = Map.new(data, &{&1["id"], &1["attributes"]["role"]})
    assert roles[a.id] == "user"
    assert roles[b.id] == "superuser"

    for key <- ~w(self first last next prev),
        do: assert(Map.has_key?(links, key))
  end

  @tag story: "ADMIN-01", story_line: "cross:auth.missing_grant"
  test "ADMIN-01 cross:auth.missing_grant a token without users:read is refused" do
    insert(:user)
    conn = service_account_conn(["users:write"])
    resp = get(conn, "/api/users")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "users:read"
  end
end
