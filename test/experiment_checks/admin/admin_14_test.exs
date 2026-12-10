Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin14Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-14: Superuser can review the instance audit trail. Over the API:
  # GET /api/audit_events with a superuser's personal access token, or a
  # service account with audit:read.

  defp project_update_by(actor, project) do
    insert(:audit,
      event: "updated",
      item_type: "project",
      item_id: project.id,
      actor_id: actor.id,
      actor_type: :user,
      changes: %{
        before: %{"description" => "Malaria reporting"},
        after: %{"description" => "Malaria case reporting"}
      }
    )
  end

  @tag story: "ADMIN-14", story_line: "story"
  test "ADMIN-14 story a superuser reviews the instance audit trail" do
    superuser = insert(:user, role: :superuser)
    actor = insert(:user)
    project = insert(:project)
    audit = project_update_by(actor, project)

    resp = superuser |> pat_conn() |> get("/api/audit_events?page_size=100")

    assert %{"data" => data, "links" => links} = json_response(resp, 200)
    assert Enum.any?(data, &(&1["id"] == audit.id))
    assert Enum.all?(data, &(&1["type"] == "audit_events"))

    for key <- ~w(self first last next prev),
        do: assert(Map.has_key?(links, key))
  end

  @tag story: "ADMIN-14", story_line: "req:1"
  test "ADMIN-14 req:1 each event shows who changed what, and when" do
    superuser = insert(:user, role: :superuser)
    actor = insert(:user, first_name: "Ada", last_name: "Lovelace")
    project = insert(:project)
    audit = project_update_by(actor, project)

    resp = superuser |> pat_conn() |> get("/api/audit_events?page_size=100")

    assert %{"data" => data} = json_response(resp, 200)
    entry = Enum.find(data, &(&1["id"] == audit.id))
    assert entry
    attrs = entry["attributes"]

    # Who
    assert attrs["actor_type"] == "user"
    assert attrs["actor_id"] == actor.id
    assert attrs["actor_display"] == "Ada Lovelace (#{actor.email})"

    # What
    assert attrs["event"] == "updated"
    assert attrs["item_type"] == "project"
    assert attrs["item_id"] == project.id

    assert attrs["changes"] == %{
             "before" => %{"description" => "Malaria reporting"},
             "after" => %{"description" => "Malaria case reporting"}
           }

    # When
    assert {:ok, _, 0} = DateTime.from_iso8601(attrs["inserted_at"])
  end

  @tag story: "ADMIN-14", story_line: "cross:auth.missing_grant"
  test "ADMIN-14 cross:auth.missing_grant a token without audit:read is refused" do
    insert(:audit)

    resp =
      ["projects:write", "users:read"]
      |> service_account_conn()
      |> get("/api/audit_events")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "audit:read"
  end
end
