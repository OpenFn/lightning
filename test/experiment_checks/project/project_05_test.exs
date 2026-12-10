Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project05Test do
  @moduledoc "PROJECT-05: Admin can allow or deny support-user access to a project."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  defp support_access(conn, project, value \\ true),
    do:
      json(conn, "PUT", "/api/projects/#{project.id}/support_access", %{
        "allow_support_access" => value
      })

  @tag story: "PROJECT-05", story_line: "story"
  test "PROJECT-05 story an admin allows, then denies, support-user access" do
    admin = insert(:user)
    support = insert(:user, support_user: true)
    project = project_with([{admin, :admin}, {insert(:user), :owner}])

    pat(admin) |> support_access(project, true) |> json_body(200)
    assert reload(project).allow_support_access == true

    pat(support) |> get_path("/api/projects/#{project.id}") |> json_body(200)

    pat(admin) |> support_access(project, false) |> json_body(200)
    assert reload(project).allow_support_access == false

    pat(support)
    |> get_path("/api/projects/#{project.id}")
    |> assert_problem(403, "forbidden")
  end

  @tag story: "PROJECT-05", story_line: "scen:project.sandbox"
  test "PROJECT-05 scen:project.sandbox support access is set separately for each sandbox" do
    owner = insert(:user)
    parent = project_with([{owner, :owner}])
    sandbox = sandbox_of(parent, [{owner, :owner}])
    sibling = sandbox_of(parent, [{owner, :owner}])

    pat(owner) |> support_access(sandbox, true) |> json_body(200)

    assert reload(sandbox).allow_support_access == true
    assert reload(parent).allow_support_access == false
    assert reload(sibling).allow_support_access == false

    pat(owner) |> support_access(parent, true) |> json_body(200)
    pat(owner) |> support_access(sandbox, false) |> json_body(200)

    assert reload(parent).allow_support_access == true
    assert reload(sandbox).allow_support_access == false
    assert reload(sibling).allow_support_access == false
  end

  @tag story: "PROJECT-05", story_line: "cross:role.none"
  test "PROJECT-05 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&support_access/2)
    assert reload(project).allow_support_access == false
  end

  @tag story: "PROJECT-05", story_line: "cross:auth.mfa_missing"
  test "PROJECT-05 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    {project, _admin} = check_mfa_missing(&support_access/2, :admin)
    assert reload(project).allow_support_access == false
  end

  @tag story: "PROJECT-05", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-05 cross:project.scheduled_for_deletion an admin can't change support access on a project scheduled for deletion" do
    {project, _admin} = check_scheduled(&support_access/2, :admin)
    assert reload(project).allow_support_access == false
  end

  @tag story: "PROJECT-05", story_line: "cross:auth.missing_grant"
  test "PROJECT-05 cross:auth.missing_grant a token without projects:write can't change support access" do
    project = check_missing_grant(&support_access/2)
    assert reload(project).allow_support_access == false
  end
end
