defmodule LightningWeb.ExperimentChecks.Collab.Collab02Test do
  @moduledoc """
  Frozen checks for COLLAB-02: Admin can add an existing user to a project.
  Route: `PUT /api/projects/:project_id/members/:user_id` (spec/projects.md,
  "Add a member or change their role").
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

  defp membership(project_id, user_id) do
    Repo.one(
      from pu in ProjectUser,
        where: pu.project_id == ^project_id and pu.user_id == ^user_id
    )
  end

  defp has_entry?(body, code, location, value) do
    Enum.any?(body["errors"] || [], fn e ->
      e["code"] == code and e[location] == value
    end)
  end

  defp recipient?(to, address) do
    Enum.any?(List.wrap(to), fn
      {_name, a} -> a == address
      a -> a == address
    end)
  end

  defp assert_emailed(address) do
    receive do
      {:email, %Swoosh.Email{to: to} = email} ->
        if recipient?(to, address), do: email, else: assert_emailed(address)
    after
      2000 -> flunk("no email was sent to #{address}")
    end
  end

  defp admin_project(attrs \\ []) do
    owner = person()
    admin = person()
    project = project_with([{owner, :owner}, {admin, :admin}], attrs)
    %{project: project, owner: owner, admin: admin}
  end

  @tag story: "COLLAB-02", story_line: "story"
  test "COLLAB-02 story an admin adds an existing user to the project",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project()
    newcomer = person()

    conn =
      conn
      |> pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "editor"})

    body = json_response(conn, 201)

    assert body["data"]["type"] == "project_members"
    assert body["data"]["id"] == newcomer.id
    assert body["data"]["attributes"]["email"] == newcomer.email
    assert body["data"]["attributes"]["role"] == "editor"

    assert %ProjectUser{role: :editor} = membership(project.id, newcomer.id)
  end

  @tag story: "COLLAB-02", story_line: "req:1"
  test "COLLAB-02 req:1 a user cannot be added as owner", %{conn: conn} do
    %{project: project, admin: admin} = admin_project()
    newcomer = person()

    conn =
      conn
      |> pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "owner"})

    body = json_response(conn, 422)

    assert body["code"] == "invalid"
    assert has_entry?(body, "one_owner", "pointer", "#/role")
    assert membership(project.id, newcomer.id) == nil
  end

  @tag story: "COLLAB-02", story_line: "req:2"
  test "COLLAB-02 req:2 each added user is emailed", %{conn: conn} do
    %{project: project, admin: admin} = admin_project()
    newcomer = person()

    conn =
      conn
      |> pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "viewer"})

    assert json_response(conn, 201)
    assert_emailed(newcomer.email)
  end

  @tag story: "COLLAB-02", story_line: "cross:role.none"
  test "COLLAB-02 cross:role.none a non-collaborator cannot add members",
       %{conn: conn} do
    %{project: project} = admin_project()
    outsider = person()
    newcomer = person()

    conn =
      conn
      |> pat(outsider)
      |> put_member(project.id, newcomer.id, %{"role" => "editor"})

    assert json_response(conn, 403)["code"] == "forbidden"
    assert membership(project.id, newcomer.id) == nil
  end

  @tag story: "COLLAB-02", story_line: "cross:auth.mfa_missing"
  test "COLLAB-02 cross:auth.mfa_missing an admin without MFA on an MFA project is refused",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project(requires_mfa: true)
    newcomer = person()

    conn =
      conn
      |> pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "editor"})

    assert json_response(conn, 403)["code"] == "forbidden"
    assert membership(project.id, newcomer.id) == nil
  end

  @tag story: "COLLAB-02", story_line: "cross:project.scheduled_for_deletion"
  test "COLLAB-02 cross:project.scheduled_for_deletion adding to a project being deleted is refused",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project(scheduled_deletion: now())
    newcomer = person()

    conn =
      conn
      |> pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "editor"})

    assert json_response(conn, 409)["code"] == "scheduled_for_deletion"
    assert membership(project.id, newcomer.id) == nil
  end

  @tag story: "COLLAB-02", story_line: "cross:auth.missing_grant"
  test "COLLAB-02 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn} do
    %{project: project} = admin_project()
    newcomer = person()

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> ServiceAccountHelpers.with_service_account(["collections:write"])

    conn = put_member(conn, project.id, newcomer.id, %{"role" => "editor"})
    body = json_response(conn, 403)

    assert body["code"] == "insufficient_scope"
    assert body["scope"] =~ "projects:write"

    assert [www] = get_resp_header(conn, "www-authenticate")
    assert www =~ ~s(error="insufficient_scope")
    assert www =~ "projects:write"

    assert membership(project.id, newcomer.id) == nil
  end
end
