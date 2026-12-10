Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin07Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-07: Superuser can edit any project from instance settings. Over the
  # API: PUT /api/projects/:id on an existing project. Replacing one needs its
  # owner or admin with a personal access token, so editing a project one is
  # not a member of is the service account's (projects:write).

  defp project_with_owner(attrs \\ []) do
    owner = insert(:user)

    project =
      insert(
        :project,
        Keyword.merge(
          [
            name: "before-edit",
            description: "Before",
            project_users: [%{user: owner, role: :owner}]
          ],
          attrs
        )
      )

    {project, owner}
  end

  @tag story: "ADMIN-07", story_line: "story"
  test "ADMIN-07 story an administrator edits a project they aren't a member of" do
    {project, _owner} = project_with_owner()

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> put("/api/projects/#{project.id}", %{
        "name" => "after-edit",
        "description" => "After"
      })

    assert %{"data" => data} = json_response(resp, 200)
    assert data["id"] == project.id
    assert data["attributes"]["name"] == "after-edit"
    assert data["attributes"]["description"] == "After"

    reloaded = reload(project)
    assert reloaded.name == "after-edit"
    assert reloaded.description == "After"
  end

  @tag story: "ADMIN-07", story_line: "cross:role.none"
  test "ADMIN-07 cross:role.none a user who isn't a collaborator can't edit the project" do
    {project, _owner} = project_with_owner()
    outsider = insert(:user)

    resp =
      outsider
      |> pat_conn()
      |> put("/api/projects/#{project.id}", %{"name" => "hijacked"})

    assert resp.status == 403
    assert code(resp) == "forbidden"
    assert reload(project).name == "before-edit"
  end

  @tag story: "ADMIN-07", story_line: "cross:auth.mfa_missing"
  test "ADMIN-07 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused" do
    {project, owner} = project_with_owner(requires_mfa: true)

    resp =
      owner
      |> pat_conn()
      |> put("/api/projects/#{project.id}", %{"name" => "no-mfa-edit"})

    assert resp.status == 403
    assert code(resp) == "forbidden"
    assert reload(project).name == "before-edit"
  end

  @tag story: "ADMIN-07", story_line: "cross:project.scheduled_for_deletion"
  test "ADMIN-07 cross:project.scheduled_for_deletion a project being deleted can't be edited" do
    {project, _owner} =
      project_with_owner(scheduled_deletion: DateTime.utc_now())

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> put("/api/projects/#{project.id}", %{"name" => "edit-while-deleting"})

    assert resp.status == 409
    assert code(resp) == "scheduled_for_deletion"
    assert reload(project).name == "before-edit"
  end

  @tag story: "ADMIN-07", story_line: "cross:auth.missing_grant"
  test "ADMIN-07 cross:auth.missing_grant a token without projects:write is refused" do
    {project, _owner} = project_with_owner()

    resp =
      ["users:write"]
      |> service_account_conn()
      |> put("/api/projects/#{project.id}", %{"name" => "no-grant"})

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "projects:write"
    assert reload(project).name == "before-edit"
  end
end
