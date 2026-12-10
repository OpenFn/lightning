Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project06Test do
  @moduledoc "PROJECT-06: Admin can set a project's run concurrency."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  # `PUT /api/projects/:id` replaces the name and description, so the body
  # carries the name it already has.
  defp set_concurrency(conn, project, value \\ 2) do
    name = Map.get(project, :name) || "unknown-project"

    json(conn, "PUT", "/api/projects/#{project.id}", %{
      "name" => name,
      "concurrency" => value
    })
  end

  @tag story: "PROJECT-06", story_line: "story"
  test "PROJECT-06 story an admin sets a project's run concurrency" do
    admin = insert(:user)
    project = project_with([{admin, :admin}, {insert(:user), :owner}])

    pat(admin) |> set_concurrency(project, 2) |> json_body(200)
    assert reload(project).concurrency == 2

    pat(admin) |> set_concurrency(reload(project), nil) |> json_body(200)
    assert reload(project).concurrency == nil
  end

  @tag story: "PROJECT-06", story_line: "cross:role.none"
  test "PROJECT-06 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&set_concurrency/2)
    assert reload(project).concurrency == nil
  end

  @tag story: "PROJECT-06", story_line: "cross:auth.mfa_missing"
  test "PROJECT-06 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    {project, _admin} = check_mfa_missing(&set_concurrency/2, :admin)
    assert reload(project).concurrency == nil
  end

  @tag story: "PROJECT-06", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-06 cross:project.scheduled_for_deletion an admin can't set concurrency on a project scheduled for deletion" do
    {project, _admin} = check_scheduled(&set_concurrency/2, :admin)
    assert reload(project).concurrency == nil
  end

  @tag story: "PROJECT-06", story_line: "cross:auth.missing_grant"
  test "PROJECT-06 cross:auth.missing_grant a token without projects:write can't set concurrency" do
    project = check_missing_grant(&set_concurrency/2)
    assert reload(project).concurrency == nil
  end
end
