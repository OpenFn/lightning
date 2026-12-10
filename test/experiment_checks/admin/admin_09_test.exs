Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin09Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  alias Lightning.Collections.Collection
  alias Lightning.Repo

  # ADMIN-09: Superuser can manage collections across all projects. Over the
  # API: GET /api/collections (superuser, or service account with
  # collections:write) lists every project's collections; the collection
  # routes under /api/projects/:project_id manage them.

  @tag story: "ADMIN-09", story_line: "story"
  test "ADMIN-09 story a superuser lists the collections of every project" do
    superuser = insert(:user, role: :superuser)
    p1 = insert(:project, name: "first-project")
    p2 = insert(:project, name: "second-project")
    c1 = insert(:collection, project: p1, name: "alpha")
    c2 = insert(:collection, project: p2, name: "beta")

    resp = superuser |> pat_conn() |> get("/api/collections?page_size=100")

    assert %{"data" => data, "links" => _} = json_response(resp, 200)
    by_id = Map.new(data, &{&1["id"], &1})

    assert by_id[c1.id]["name"] == "alpha"
    assert by_id[c1.id]["project_id"] == p1.id
    assert by_id[c1.id]["project_name"] == "first-project"
    assert by_id[c2.id]["name"] == "beta"
    assert by_id[c2.id]["project_id"] == p2.id
    assert by_id[c2.id]["project_name"] == "second-project"
  end

  @tag story: "ADMIN-09", story_line: "cross:role.none"
  test "ADMIN-09 cross:role.none a user who isn't a collaborator can't reach a project's collection" do
    outsider = insert(:user)
    collection = insert(:collection, name: "private-one")

    resp =
      outsider
      |> pat_conn()
      |> get(
        "/api/projects/#{collection.project_id}/collections/#{collection.id}"
      )

    assert resp.status == 403
    assert code(resp) == "forbidden"
  end

  @tag story: "ADMIN-09", story_line: "cross:auth.mfa_missing"
  test "ADMIN-09 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused" do
    owner = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: owner, role: :owner}]
      )

    collection = insert(:collection, project: project, name: "mfa-guarded")

    resp =
      owner
      |> pat_conn()
      |> get("/api/projects/#{project.id}/collections/#{collection.id}")

    assert resp.status == 403
    assert code(resp) == "forbidden"
  end

  @tag story: "ADMIN-09", story_line: "cross:project.scheduled_for_deletion"
  test "ADMIN-09 cross:project.scheduled_for_deletion a collection in a project being deleted answers 409" do
    project = insert(:project, scheduled_deletion: DateTime.utc_now())
    id = Ecto.UUID.generate()

    resp =
      ["collections:write"]
      |> service_account_conn()
      |> put("/api/projects/#{project.id}/collections/#{id}", %{
        "name" => "too-late"
      })

    assert resp.status == 409
    assert code(resp) == "scheduled_for_deletion"
    refute Repo.get(Collection, id)
  end

  @tag story: "ADMIN-09", story_line: "cross:auth.missing_grant"
  test "ADMIN-09 cross:auth.missing_grant a token without collections:write is refused" do
    insert(:collection)

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> get("/api/collections")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "collections:write"
  end
end
