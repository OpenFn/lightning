Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project10Test do
  @moduledoc "PROJECT-10: Viewer can download a project as YAML."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  defp download(conn, project),
    do: get_path(conn, "/api/provision/yaml?id=#{project.id}")

  @tag story: "PROJECT-10", story_line: "story"
  test "PROJECT-10 story a viewer downloads a project as YAML" do
    viewer = insert(:user)

    project =
      project_with([{viewer, :viewer}, {insert(:user), :owner}],
        name: "yaml-download-project"
      )

    insert(:simple_workflow, project: project, name: "yaml-workflow")

    conn = pat(viewer) |> download(project)

    assert conn.status == 200, "got #{conn.status}: #{conn.resp_body}"
    [content_type] = Plug.Conn.get_resp_header(conn, "content-type")
    assert content_type =~ "text/yaml"
    assert conn.resp_body =~ "yaml-download-project"
    assert conn.resp_body =~ "yaml-workflow"
  end

  @tag story: "PROJECT-10", story_line: "cross:role.none"
  test "PROJECT-10 cross:role.none a non-collaborator is refused as if the project weren't there" do
    check_role_none(&download/2)
  end

  @tag story: "PROJECT-10", story_line: "cross:auth.mfa_missing"
  test "PROJECT-10 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it" do
    check_mfa_missing(&download/2, :viewer)
  end

  @tag story: "PROJECT-10", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-10 cross:project.scheduled_for_deletion a viewer can't download a project scheduled for deletion" do
    check_scheduled(&download/2, :viewer)
  end

  @tag story: "PROJECT-10", story_line: "cross:auth.missing_grant"
  test "PROJECT-10 cross:auth.missing_grant a token without projects:write can't download a project" do
    check_missing_grant(&download/2)
  end
end
