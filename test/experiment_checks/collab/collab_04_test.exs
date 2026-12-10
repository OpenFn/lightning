defmodule LightningWeb.ExperimentChecks.Collab.Collab04Test do
  @moduledoc """
  Frozen checks for COLLAB-04: Superuser can change a collaborator's role.
  Route: `PUT /api/projects/:project_id/members/:user_id` on an existing
  member (spec/projects.md, "Add a member or change their role").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories

  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.ServiceAccountHelpers

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp person(attrs \\ []),
    do: insert(:user, Keyword.merge([confirmed_at: now()], attrs))

  defp superuser, do: person(role: :superuser)

  defp project_with(members, attrs) do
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

  defp put_member(conn, project_id, user_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put("/api/projects/#{project_id}/members/#{user_id}", Jason.encode!(body))
  end

  defp role_of(project_id, user_id) do
    Repo.one(
      from pu in ProjectUser,
        where: pu.project_id == ^project_id and pu.user_id == ^user_id,
        select: pu.role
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

  @tag story: "COLLAB-04", story_line: "story"
  test "COLLAB-04 story a superuser changes a collaborator's role",
       %{conn: conn} do
    %{project: project, editor: editor} = team()

    conn =
      conn
      |> pat(superuser())
      |> put_member(project.id, editor.id, %{"role" => "viewer"})

    body = json_response(conn, 200)

    assert body["data"]["type"] == "project_members"
    assert body["data"]["id"] == editor.id
    assert body["data"]["attributes"]["role"] == "viewer"
    assert role_of(project.id, editor.id) == :viewer
  end

  @tag story: "COLLAB-04", story_line: "scen:role.owner"
  test "COLLAB-04 scen:role.owner a project owner who is not a superuser is refused",
       %{conn: conn} do
    %{project: project, owner: owner, editor: editor} = team()

    conn =
      conn
      |> pat(owner)
      |> put_member(project.id, editor.id, %{"role" => "viewer"})

    assert json_response(conn, 403)["code"] == "forbidden"
    assert role_of(project.id, editor.id) == :editor
  end

  @tag story: "COLLAB-04", story_line: "req:1"
  test "COLLAB-04 req:1 a project always keeps exactly one owner",
       %{conn: conn} do
    %{project: project, owner: owner, admin: admin} = team()
    su = superuser()

    demote =
      conn
      |> pat(su)
      |> put_member(project.id, owner.id, %{"role" => "admin"})

    body = json_response(demote, 422)
    assert body["code"] == "invalid"
    assert has_entry?(body, "one_owner", "pointer", "#/role")

    promote =
      build_conn()
      |> pat(su)
      |> put_member(project.id, admin.id, %{"role" => "owner"})

    body = json_response(promote, 422)
    assert body["code"] == "invalid"
    assert has_entry?(body, "one_owner", "pointer", "#/role")

    assert role_of(project.id, owner.id) == :owner
    assert role_of(project.id, admin.id) == :admin
  end

  @tag story: "COLLAB-04", story_line: "cross:role.none"
  test "COLLAB-04 cross:role.none a non-collaborator who is not a superuser is refused",
       %{conn: conn} do
    %{project: project, editor: editor} = team()

    conn =
      conn
      |> pat(person())
      |> put_member(project.id, editor.id, %{"role" => "viewer"})

    assert json_response(conn, 403)["code"] == "forbidden"
    assert role_of(project.id, editor.id) == :editor
  end

  @tag story: "COLLAB-04", story_line: "cross:auth.mfa_missing"
  test "COLLAB-04 cross:auth.mfa_missing a superuser without MFA on an MFA project is refused",
       %{conn: conn} do
    %{project: project, editor: editor} = team(requires_mfa: true)

    conn =
      conn
      |> pat(superuser())
      |> put_member(project.id, editor.id, %{"role" => "viewer"})

    assert json_response(conn, 403)["code"] == "forbidden"
    assert role_of(project.id, editor.id) == :editor
  end

  @tag story: "COLLAB-04", story_line: "cross:project.scheduled_for_deletion"
  test "COLLAB-04 cross:project.scheduled_for_deletion changing a role on a project being deleted is refused",
       %{conn: conn} do
    %{project: project, editor: editor} = team(scheduled_deletion: now())

    conn =
      conn
      |> pat(superuser())
      |> put_member(project.id, editor.id, %{"role" => "viewer"})

    assert json_response(conn, 409)["code"] == "scheduled_for_deletion"
    assert role_of(project.id, editor.id) == :editor
  end

  @tag story: "COLLAB-04", story_line: "cross:auth.missing_grant"
  test "COLLAB-04 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn} do
    %{project: project, editor: editor} = team()

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> ServiceAccountHelpers.with_service_account(["collections:write"])

    conn = put_member(conn, project.id, editor.id, %{"role" => "viewer"})
    body = json_response(conn, 403)

    assert body["code"] == "insufficient_scope"
    assert body["scope"] =~ "projects:write"

    assert [www] = get_resp_header(conn, "www-authenticate")
    assert www =~ ~s(error="insufficient_scope")
    assert www =~ "projects:write"

    assert role_of(project.id, editor.id) == :editor
  end
end
