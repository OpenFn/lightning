Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin05Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-05: Superuser can list all projects on the instance. Over the API
  # today, only the service account (projects:write) gets every project from
  # GET /api/projects; a superuser's token gets only their own.

  @tag story: "ADMIN-05", story_line: "story"
  test "ADMIN-05 story an administrator lists every project on the instance" do
    someone = insert(:user)

    owned =
      insert(:project,
        name: "aaa-owned",
        project_users: [%{user: someone, role: :owner}]
      )

    memberless = insert(:project, name: "bbb-memberless")
    scheduled = insert(:project, scheduled_deletion: DateTime.utc_now())

    conn = service_account_conn(["projects:write"])
    resp = get(conn, "/api/projects?page_size=100")

    assert %{"data" => data, "links" => _} = json_response(resp, 200)
    ids = Enum.map(data, & &1["id"])

    assert owned.id in ids
    assert memberless.id in ids
    refute scheduled.id in ids

    entry = Enum.find(data, &(&1["id"] == owned.id))
    assert entry["type"] == "projects"
    assert entry["attributes"]["name"] == "aaa-owned"
  end

  @tag story: "ADMIN-05", story_line: "cross:auth.missing_grant"
  test "ADMIN-05 cross:auth.missing_grant a token without projects:write is refused" do
    insert(:project)
    conn = service_account_conn(["users:read"])

    resp = get(conn, "/api/projects")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "projects:write"
  end
end
