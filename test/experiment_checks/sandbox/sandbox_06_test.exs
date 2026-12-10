Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Sandbox.Sandbox06Test do
  @moduledoc """
  SANDBOX-06: Admin can restore a sandbox scheduled for deletion.

  Route: `DELETE /api/projects/:id/scheduled_deletion` with the sandbox's id
  (spec/projects.md, "Cancel a project's deletion"). "For a sandbox, the
  tokens that may delete it may also cancel."
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Sandbox.Support

  alias Lightning.Projects.Project

  defp restore(conn, id),
    do: do_delete(conn, "/api/projects/#{id}/scheduled_deletion")

  defp scheduled_sandbox_with_admin(sandbox_attrs \\ []) do
    {parent, _owner} = root_project()

    sandbox =
      sandbox_of(parent, Keyword.merge([name: "to-restore"], sandbox_attrs))

    member(sandbox, :owner)
    admin = member(sandbox, :admin)
    sandbox = schedule_deletion!(sandbox)
    %{parent: parent, sandbox: sandbox, admin: admin}
  end

  defp still_scheduled?(id),
    do: not is_nil(Repo.get!(Project, id).scheduled_deletion)

  @tag story: "SANDBOX-06", story_line: "story"
  test "SANDBOX-06 story an admin restores a sandbox scheduled for deletion" do
    %{sandbox: sandbox, admin: admin} = scheduled_sandbox_with_admin()

    conn = admin |> pat() |> restore(sandbox.id)

    assert conn.status == 200, conn.resp_body
    assert body(conn)["data"]["id"] == sandbox.id
    assert body(conn)["data"]["attributes"]["name"] == "to-restore"
    refute still_scheduled?(sandbox.id)
  end

  @tag story: "SANDBOX-06", story_line: "cross:role.none"
  test "SANDBOX-06 cross:role.none a non-collaborator is refused as if the sandbox were not there" do
    %{sandbox: sandbox} = scheduled_sandbox_with_admin()

    conn = insert(:user) |> pat() |> restore(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert still_scheduled?(sandbox.id)
  end

  @tag story: "SANDBOX-06", story_line: "cross:auth.mfa_missing"
  test "SANDBOX-06 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused" do
    %{sandbox: sandbox, admin: admin} =
      scheduled_sandbox_with_admin(requires_mfa: true)

    conn = admin |> pat() |> restore(sandbox.id)

    assert_problem!(conn, 403, "forbidden")
    assert still_scheduled?(sandbox.id)
  end

  @tag story: "SANDBOX-06", story_line: "cross:auth.missing_grant"
  test "SANDBOX-06 cross:auth.missing_grant a token without projects:write is refused" do
    %{sandbox: sandbox} = scheduled_sandbox_with_admin()

    conn = token_without_projects_grant() |> restore(sandbox.id)

    assert_missing_projects_grant!(conn)
    assert still_scheduled?(sandbox.id)
  end
end
