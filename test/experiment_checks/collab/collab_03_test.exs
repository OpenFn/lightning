defmodule LightningWeb.ExperimentChecks.Collab.Collab03Test do
  @moduledoc """
  Frozen checks for COLLAB-03: Admin can invite someone without an account to
  a project. Route: `POST /api/projects/:project_id/invitations`
  (spec/projects.md, "Invite someone new to a project").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories

  alias Lightning.Accounts.User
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

  defp invite(conn, project_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/projects/#{project_id}/invitations", Jason.encode!(body))
  end

  defp invitee(role \\ "editor") do
    %{
      "email" => "invitee-#{System.unique_integer([:positive])}@example.org",
      "first_name" => "Grace",
      "last_name" => "Hopper",
      "role" => role
    }
  end

  defp user_by_email(email),
    do: Repo.one(from u in User, where: u.email == ^email)

  defp membership(project_id, user_id) do
    Repo.one(
      from pu in ProjectUser,
        where: pu.project_id == ^project_id and pu.user_id == ^user_id
    )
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

  @tag story: "COLLAB-03", story_line: "story"
  test "COLLAB-03 story an admin invites someone without an account to the project",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project()
    params = invitee("viewer")

    conn = conn |> pat(admin) |> invite(project.id, params)
    body = json_response(conn, 201)

    assert body["data"]["type"] == "project_members"
    assert body["data"]["attributes"]["email"] == params["email"]
    assert body["data"]["attributes"]["role"] == "viewer"

    assert %User{id: user_id} = user_by_email(params["email"])
    assert body["data"]["id"] == user_id
  end

  @tag story: "COLLAB-03", story_line: "req:1"
  test "COLLAB-03 req:1 creates their account, adds them to the project at once, and emails them a link to set a password",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project()
    params = invitee("editor")

    conn = conn |> pat(admin) |> invite(project.id, params)
    assert json_response(conn, 201)

    assert %User{} = user = user_by_email(params["email"])
    assert user.first_name == "Grace"
    assert user.last_name == "Hopper"
    assert %ProjectUser{role: :editor} = membership(project.id, user.id)

    email = assert_emailed(params["email"])
    text = "#{email.text_body} #{email.html_body}"
    assert text =~ "http"
  end

  @tag story: "COLLAB-03", story_line: "cross:role.none"
  test "COLLAB-03 cross:role.none a non-collaborator cannot invite",
       %{conn: conn} do
    %{project: project} = admin_project()
    outsider = person()
    params = invitee()

    conn = conn |> pat(outsider) |> invite(project.id, params)

    assert json_response(conn, 403)["code"] == "forbidden"
    assert user_by_email(params["email"]) == nil
  end

  @tag story: "COLLAB-03", story_line: "cross:auth.mfa_missing"
  test "COLLAB-03 cross:auth.mfa_missing an admin without MFA on an MFA project is refused",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project(requires_mfa: true)
    params = invitee()

    conn = conn |> pat(admin) |> invite(project.id, params)

    assert json_response(conn, 403)["code"] == "forbidden"
    assert user_by_email(params["email"]) == nil
  end

  @tag story: "COLLAB-03", story_line: "cross:project.scheduled_for_deletion"
  test "COLLAB-03 cross:project.scheduled_for_deletion inviting to a project being deleted is refused",
       %{conn: conn} do
    %{project: project, admin: admin} = admin_project(scheduled_deletion: now())
    params = invitee()

    conn = conn |> pat(admin) |> invite(project.id, params)

    assert json_response(conn, 409)["code"] == "scheduled_for_deletion"
    assert user_by_email(params["email"]) == nil
  end

  @tag story: "COLLAB-03", story_line: "cross:auth.missing_grant"
  test "COLLAB-03 cross:auth.missing_grant a service account token without projects:write is refused",
       %{conn: conn} do
    %{project: project} = admin_project()
    params = invitee()

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> ServiceAccountHelpers.with_service_account(["collections:write"])

    conn = invite(conn, project.id, params)
    body = json_response(conn, 403)

    assert body["code"] == "insufficient_scope"
    assert body["scope"] =~ "projects:write"

    assert [www] = get_resp_header(conn, "www-authenticate")
    assert www =~ ~s(error="insufficient_scope")
    assert www =~ "projects:write"

    assert user_by_email(params["email"]) == nil
  end
end
