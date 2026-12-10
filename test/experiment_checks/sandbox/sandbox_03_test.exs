Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox03Test do
  @moduledoc """
  SANDBOX-03: Admin can edit a sandbox's details.

  Route: `PUT /api/projects/:id` with the sandbox's id (spec/projects.md,
  "Create or replace a project"; notes/register.md maps `PATCH /sandboxes/:id`
  here). Replacing needs the project's owner or admin.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  @details %{"name" => "renamed-sandbox", "description" => "Testing new forms"}

  defp sandbox_with_admin(sandbox_attrs \\ []) do
    {parent, _owner} = root_project()

    sandbox =
      sandbox_of(parent, Keyword.merge([name: "old-name"], sandbox_attrs))

    member(sandbox, :owner)
    admin = member(sandbox, :admin)
    %{parent: parent, sandbox: sandbox, admin: admin}
  end

  defp edit(conn, id, body \\ @details),
    do: put_json(conn, "/api/projects/#{id}", body)

  @tag story: "SANDBOX-03", story_line: "story"
  test "SANDBOX-03 story an admin edits a sandbox's details" do
    %{sandbox: sandbox, admin: admin} = sandbox_with_admin()

    conn = admin |> pat() |> edit(sandbox.id)

    assert conn.status == 200, conn.resp_body
    assert body(conn)["data"]["id"] == sandbox.id
    assert body(conn)["data"]["attributes"]["name"] == "renamed-sandbox"
    assert body(conn)["data"]["attributes"]["description"] == "Testing new forms"

    saved = Repo.get!(Project, sandbox.id)
    assert saved.name == "renamed-sandbox"
    assert saved.description == "Testing new forms"
    assert saved.parent_id == sandbox.parent_id
  end

  @tag story: "SANDBOX-03", story_line: "cross:role.none"
  test "SANDBOX-03 cross:role.none a non-collaborator is refused as if the sandbox were not there" do
    %{sandbox: sandbox} = sandbox_with_admin()
    outsider = insert(:user)

    conn = outsider |> pat() |> edit(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert Repo.get!(Project, sandbox.id).name == "old-name"
  end

  @tag story: "SANDBOX-03", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-03 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused" do
    %{sandbox: sandbox, admin: admin} = sandbox_with_admin(requires_mfa: true)

    conn = admin |> pat() |> edit(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert Repo.get!(Project, sandbox.id).name == "old-name"
  end

  @tag story: "SANDBOX-03", story_line: "cross:project.scheduled_for_deletion"
  test "SANDBOX-03 cross:project.scheduled_for_deletion a sandbox being deleted is refused" do
    %{sandbox: sandbox, admin: admin} = sandbox_with_admin()
    schedule_deletion!(sandbox)

    conn = admin |> pat() |> edit(sandbox.id)

    assert_problem!(conn, 409, "scheduled_for_deletion")
    assert Repo.get!(Project, sandbox.id).name == "old-name"
  end

  @tag story: "SANDBOX-03", story_line: "cross:auth.missing_grant"
  test "SANDBOX-03 cross:auth.missing_grant a token without projects:write is refused" do
    %{sandbox: sandbox} = sandbox_with_admin()

    conn = token_without_projects_grant() |> edit(sandbox.id)

    assert_missing_projects_grant!(conn)
    assert Repo.get!(Project, sandbox.id).name == "old-name"
  end
end
