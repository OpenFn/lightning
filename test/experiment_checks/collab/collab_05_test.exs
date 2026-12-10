defmodule LightningWeb.ExperimentChecks.Collab.Collab05Test do
  @moduledoc """
  Frozen checks for COLLAB-05: Admin can remove a collaborator from a project.
  Route: `DELETE /api/projects/:project_id/members/:user_id`
  (spec/projects.md, "Remove a member").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.ServiceAccountHelpers

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp person(attrs \\ []),
    do: insert(:user, Keyword.merge([confirmed_at: now()], attrs))

  defp project_with(members, attrs \\ []) do
    insert(
      :project,
      Keyword.merge(
        [
          project_users:
            Enum.map(members, fn {user, role} ->
              build(:project_user, user: user, role: role)
            end)
        ],
        attrs
      )
    )
  end

  defp pat(conn, user) do
    token = Lightning.Accounts.generate_api_token(user)

    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
  end

  defp remove_member(conn, project_id, user_id),
    do: delete(conn, "/api/projects/#{project_id}/members/#{user_id}")

  defp member?(project_id, user_id) do
    Repo.exists?(
      from pu in ProjectUser,
        where: pu.project_id == ^project_id and pu.user_id == ^user_id
    )
  end

  defp linked?(project_id, credential_id) do
    Repo.exists?(
      from pc in ProjectCredential,
        where:
          pc.project_id == ^project_id and pc.credential_id == ^credential_id
    )
  end

  defp has_entry?(body, code, location, value) do
    Enum.any?(body["errors"] || [], fn e ->
      e["code"] == code and e[location] == value
    end)
  end

  defp team(attrs \\ []) do
    owner = person()
    admin = person()
    editor = person()

    project =
      project_with([{owner, :owner}, {admin, :admin}, {editor, :editor}], attrs)

    %{project: project, owner: owner, admin: admin, editor: editor}
  end

  @tag story: "COLLAB-05", story_line: "story"
  test "COLLAB-05 story an admin removes a collaborator from the project",
       %{conn: conn} do
    %{project: project, admin: admin, editor: editor} = team()

    conn = conn |> pat(admin) |> remove_member(project.id, editor.id)

    assert response(conn, 204) == ""
    refute member?(project.id, editor.id)
  end

  @tag story: "COLLAB-05", story_line: "req:1"
  test "COLLAB-05 req:1 the owner cannot be removed, nor can admins remove themselves",
       %{conn: conn} do
    %{project: project, owner: owner, admin: admin} = team()

    owner_removal = conn |> pat(admin) |> remove_member(project.id, owner.id)
    body = json_response(owner_removal, 422)
    assert body["code"] == "invalid"
    assert has_entry?(body, "one_owner", "path", "user_id")
    assert member?(project.id, owner.id)

    self_removal =
      build_conn() |> pat(admin) |> remove_member(project.id, admin.id)

    body = json_response(self_removal, 422)
    assert body["code"] == "invalid"
    assert has_entry?(body, "not_allowed", "path", "user_id")
    assert member?(project.id, admin.id)
  end

  @tag story: "COLLAB-05", story_line: "req:2"
  test "COLLAB-05 req:2 the removed collaborator's credentials are unlinked from the project",
       %{conn: conn} do
    %{project: project, admin: admin, editor: editor} = team()

    theirs = insert(:credential, user: editor)
    insert(:project_credential, project: project, credential: theirs)

    someone_elses = insert(:credential, user: admin)
    insert(:project_credential, project: project, credential: someone_elses)

    conn = conn |> pat(admin) |> remove_member(project.id, editor.id)
    assert response(conn, 204)

    refute linked?(project.id, theirs.id)
    assert linked?(project.id, someone_elses.id)
  end

  @tag story: "COLLAB-05", story_line: "scen:project.sandbox"
  test "COLLAB-05 scen:project.sandbox admins and owners of the parent project cannot be removed from a sandbox" do
    parent_owner = person()
    parent_admin = person()
    parent = project_with([{parent_owner, :owner}, {parent_admin, :admin}])

    sandbox_owner = person()

    sandbox =
      project_with(
        [
          {sandbox_owner, :owner},
          {parent_admin, :admin},
          {parent_owner, :admin}
        ],
        parent_id: parent.id
      )

    for target <- [parent_admin, parent_owner] do
      resp =
        build_conn()
        |> pat(sandbox_owner)
        |> remove_member(sandbox.id, target.id)

      body = json_response(resp, 422)
      assert body["code"] == "invalid"
      assert has_entry?(body, "not_allowed", "path", "user_id")
      assert member?(sandbox.id, target.id)
    end
  end

  @tag story: "COLLAB-05", story_line: "cross:role.none"
  test "COLLAB-05 cross:role.none a non-collaborator cannot remove members",
       %{conn: conn} do
    %{project: project, editor: editor} = team()

    conn = conn |> pat(person()) |> remove_member(project.id, editor.id)

    assert json_response(conn, 403)["code"] == "forbidden"
    assert member?(project.id, editor.id)
  end

  @tag story: "COLLAB-05", story_line: "cross:auth.mfa_missing"
  test "COLLAB-05 cross:auth.mfa_missing an admin without MFA on an MFA project is refused",
       %{conn: conn} do
    %{project: project, admin: admin, editor: editor} = team(requires_mfa: true)

    conn = conn |> pat(admin) |> remove_member(project.id, editor.id)

    assert json_response(conn, 403)["code"] == "forbidden"
    assert member?(project.id, editor.id)
  end

  @tag story: "COLLAB-05", story_line: "cross:project.scheduled_for_deletion"
  test "COLLAB-05 cross:project.scheduled_for_deletion removing from a project being deleted is refused",
       %{conn: conn} do
    %{project: project, admin: admin, editor: editor} =
      team(scheduled_deletion: now())

    conn = conn |> pat(admin) |> remove_member(project.id, editor.id)

    assert json_response(conn, 409)["code"] == "scheduled_for_deletion"
    assert member?(project.id, editor.id)
  end

  @tag story: "COLLAB-05", story_line: "cross:auth.missing_grant"
  test "COLLAB-05 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn} do
    %{project: project, editor: editor} = team()

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> ServiceAccountHelpers.with_service_account(["collections:write"])

    conn = remove_member(conn, project.id, editor.id)
    body = json_response(conn, 403)

    assert body["code"] == "insufficient_scope"
    assert body["scope"] =~ "projects:write"

    assert [www] = get_resp_header(conn, "www-authenticate")
    assert www =~ ~s(error="insufficient_scope")
    assert www =~ "projects:write"

    assert member?(project.id, editor.id)
  end
end
