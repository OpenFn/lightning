Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin08Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  # ADMIN-08: Superuser can schedule any project for deletion. Over the API:
  # DELETE /api/projects/:id (project owner, or service account with
  # projects:write) and DELETE /api/projects/:id/scheduled_deletion
  # (superuser, or service account).

  defp project_with_owner(attrs \\ []) do
    owner = insert(:user)

    project =
      insert(
        :project,
        Keyword.merge([project_users: [%{user: owner, role: :owner}]], attrs)
      )

    {project, owner}
  end

  @tag story: "ADMIN-08", story_line: "story"
  test "ADMIN-08 story an administrator schedules a project they aren't a member of for deletion" do
    {project, _owner} = project_with_owner()

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> delete("/api/projects/#{project.id}")

    assert resp.status == 204
    assert resp.resp_body == ""
    refute is_nil(reload(project).scheduled_deletion)
  end

  @tag story: "ADMIN-08", story_line: "req:1"
  test "ADMIN-08 req:1 a scheduled deletion can be cancelled" do
    {project, _owner} = project_with_owner()
    superuser = insert(:user, role: :superuser)

    scheduled =
      ["projects:write"]
      |> service_account_conn()
      |> delete("/api/projects/#{project.id}")

    assert scheduled.status == 204
    refute is_nil(reload(project).scheduled_deletion)

    resp =
      superuser
      |> pat_conn()
      |> delete("/api/projects/#{project.id}/scheduled_deletion")

    assert %{"data" => data} = json_response(resp, 200)
    assert data["id"] == project.id
    assert data["type"] == "projects"
    assert is_nil(reload(project).scheduled_deletion)
  end

  @tag story: "ADMIN-08", story_line: "cross:role.none"
  test "ADMIN-08 cross:role.none a user who isn't a collaborator can't delete the project" do
    {project, _owner} = project_with_owner()
    outsider = insert(:user)

    resp = outsider |> pat_conn() |> delete("/api/projects/#{project.id}")

    assert resp.status == 403
    assert code(resp) == "forbidden"
    assert is_nil(reload(project).scheduled_deletion)
  end

  @tag story: "ADMIN-08", story_line: "cross:auth.mfa_missing"
  test "ADMIN-08 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused" do
    {project, owner} = project_with_owner(requires_mfa: true)

    resp = owner |> pat_conn() |> delete("/api/projects/#{project.id}")

    assert resp.status == 403
    assert code(resp) == "forbidden"
    assert is_nil(reload(project).scheduled_deletion)
  end

  @tag story: "ADMIN-08", story_line: "cross:project.scheduled_for_deletion"
  test "ADMIN-08 cross:project.scheduled_for_deletion a project already being deleted answers 409" do
    at = DateTime.utc_now() |> DateTime.truncate(:second)
    {project, _owner} = project_with_owner(scheduled_deletion: at)

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> delete("/api/projects/#{project.id}")

    assert resp.status == 409
    assert code(resp) == "scheduled_for_deletion"
    assert reload(project).scheduled_deletion == at
  end

  @tag story: "ADMIN-08", story_line: "cross:auth.missing_grant"
  test "ADMIN-08 cross:auth.missing_grant a token without projects:write is refused" do
    {project, _owner} = project_with_owner()

    resp =
      ["users:write"]
      |> service_account_conn()
      |> delete("/api/projects/#{project.id}")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "projects:write"
    assert is_nil(reload(project).scheduled_deletion)
  end
end
