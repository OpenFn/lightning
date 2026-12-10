defmodule LightningWeb.ExperimentChecks.Collab.Collab01Test do
  @moduledoc """
  Frozen checks for COLLAB-01: Viewer can see who is in a project and their
  roles. Route: `GET /api/projects/:project_id/members` (spec/projects.md,
  "List a project's members").
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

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

  defp list_members(conn, project_id),
    do: get(conn, "/api/projects/#{project_id}/members")

  defp four_member_project(attrs \\ []) do
    owner = person(first_name: "Ada")
    admin = person(first_name: "Bea")
    editor = person(first_name: "Cy")
    viewer = person(first_name: "Dee")

    project =
      project_with(
        [
          {owner, :owner},
          {admin, :admin},
          {editor, :editor},
          {viewer, :viewer}
        ],
        attrs
      )

    %{
      project: project,
      owner: owner,
      admin: admin,
      editor: editor,
      viewer: viewer
    }
  end

  @tag story: "COLLAB-01", story_line: "story"
  test "COLLAB-01 story a viewer lists the project's members with their roles",
       %{conn: conn} do
    %{project: project} = ctx = four_member_project()

    conn = conn |> pat(ctx.viewer) |> list_members(project.id)
    body = json_response(conn, 200)

    entries = body["data"]
    assert is_list(entries)

    by_id = Map.new(entries, &{&1["id"], &1})

    for {key, role} <- [
          owner: "owner",
          admin: "admin",
          editor: "editor",
          viewer: "viewer"
        ] do
      user = Map.fetch!(ctx, key)
      entry = Map.fetch!(by_id, user.id)

      assert entry["type"] == "project_members"
      assert entry["attributes"]["email"] == user.email
      assert entry["attributes"]["role"] == role
    end

    assert length(entries) == 4
  end

  @tag story: "COLLAB-01", story_line: "cross:role.none"
  test "COLLAB-01 cross:role.none a non-collaborator is refused as if the project weren't there",
       %{conn: conn} do
    %{project: project} = four_member_project()
    outsider = person()

    conn = conn |> pat(outsider) |> list_members(project.id)
    body = json_response(conn, 403)

    assert body["code"] == "forbidden"
    refute inspect(body) =~ "@example.com"
  end

  @tag story: "COLLAB-01", story_line: "cross:auth.mfa_missing"
  test "COLLAB-01 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused",
       %{conn: conn} do
    %{project: project} = ctx = four_member_project(requires_mfa: true)

    conn = conn |> pat(ctx.viewer) |> list_members(project.id)
    body = json_response(conn, 403)

    assert body["code"] == "forbidden"
  end

  @tag story: "COLLAB-01", story_line: "cross:project.scheduled_for_deletion"
  test "COLLAB-01 cross:project.scheduled_for_deletion listing members of a project being deleted is refused",
       %{conn: conn} do
    %{project: project} = ctx = four_member_project(scheduled_deletion: now())

    conn = conn |> pat(ctx.viewer) |> list_members(project.id)
    body = json_response(conn, 409)

    assert body["code"] == "scheduled_for_deletion"
  end

  @tag story: "COLLAB-01", story_line: "cross:auth.missing_grant"
  test "COLLAB-01 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn} do
    %{project: project} = four_member_project()

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> ServiceAccountHelpers.with_service_account(["collections:write"])

    conn = list_members(conn, project.id)
    body = json_response(conn, 403)

    assert body["code"] == "insufficient_scope"
    assert body["scope"] =~ "projects:write"

    assert [www] = get_resp_header(conn, "www-authenticate")
    assert www =~ ~s(error="insufficient_scope")
    assert www =~ "projects:write"
  end
end
