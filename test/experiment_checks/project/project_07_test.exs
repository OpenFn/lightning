Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project07Test do
  @moduledoc "PROJECT-07: Admin can set a project's data retention."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  @body %{
    "retention_policy" => "retain_all",
    "history_retention_period" => 30,
    "dataclip_retention_period" => 7
  }

  defp set_retention(conn, project, body \\ @body),
    do: json(conn, "PUT", "/api/projects/#{project.id}/data_retention", body)

  @tag story: "PROJECT-07", story_line: "story"
  test "PROJECT-07 story an admin sets a project's data retention" do
    admin = insert(:user)
    project = project_with([{admin, :admin}, {insert(:user), :owner}])

    body = pat(admin) |> set_retention(project) |> json_body(200)
    assert body["data"]["id"] == project.id

    project = reload(project)
    assert project.retention_policy == :retain_all
    assert project.history_retention_period == 30
    assert project.dataclip_retention_period == 7
  end

  @tag story: "PROJECT-07", story_line: "req:1"
  test "PROJECT-07 req:1 history and input/output data have separate periods, and keeping no data is possible" do
    admin = insert(:user)
    project = project_with([{admin, :owner}])

    pat(admin)
    |> set_retention(project, %{
      "retention_policy" => "retain_all",
      "history_retention_period" => 90,
      "dataclip_retention_period" => 14
    })
    |> json_body(200)

    project = reload(project)
    assert project.history_retention_period == 90
    assert project.dataclip_retention_period == 14

    pat(admin)
    |> set_retention(project, %{
      "retention_policy" => "erase_all",
      "history_retention_period" => 90,
      "dataclip_retention_period" => nil
    })
    |> json_body(200)

    project = reload(project)
    assert project.retention_policy == :erase_all
    assert project.history_retention_period == 90
    assert project.dataclip_retention_period == nil
  end

  @tag story: "PROJECT-07", story_line: "cross:role.none"
  test "PROJECT-07 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&set_retention/2)
    assert reload(project).history_retention_period == nil
  end

  @tag story: "PROJECT-07", story_line: "cross:auth.mfa_missing"
  test "PROJECT-07 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    {project, _admin} = check_mfa_missing(&set_retention/2, :admin)
    assert reload(project).history_retention_period == nil
  end

  @tag story: "PROJECT-07", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-07 cross:project.scheduled_for_deletion an admin can't set retention on a project scheduled for deletion" do
    {project, _admin} = check_scheduled(&set_retention/2, :admin)
    assert reload(project).history_retention_period == nil
  end

  @tag story: "PROJECT-07", story_line: "cross:auth.missing_grant"
  test "PROJECT-07 cross:auth.missing_grant a token without projects:write can't set retention" do
    project = check_missing_grant(&set_retention/2)
    assert reload(project).history_retention_period == nil
  end
end
