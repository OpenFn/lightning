Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project08Test do
  @moduledoc "PROJECT-08: Viewer can turn failure alerts on or off for themselves in a project."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  defp set_alerts(conn, project_id, user_id, failure_alert),
    do:
      json(
        conn,
        "PUT",
        "/api/projects/#{project_id}/members/#{user_id}/notifications",
        %{"failure_alert" => failure_alert, "digest" => "never"}
      )

  defp membership(project, user),
    do: Repo.get_by!(ProjectUser, project_id: project.id, user_id: user.id)

  @tag story: "PROJECT-08", story_line: "story"
  test "PROJECT-08 story a viewer turns failure alerts on, then off, for themselves" do
    viewer = insert(:user)
    project = project_with([{viewer, :viewer}, {insert(:user), :owner}])

    body = pat(viewer) |> set_alerts(project.id, viewer.id, true) |> json_body(200)
    assert body["data"]["id"] == viewer.id
    assert body["data"]["attributes"]["failure_alert"] == true
    assert membership(project, viewer).failure_alert == true

    body = pat(viewer) |> set_alerts(project.id, viewer.id, false) |> json_body(200)
    assert body["data"]["attributes"]["failure_alert"] == false
    assert membership(project, viewer).failure_alert == false
  end

  @tag story: "PROJECT-08", story_line: "req:1"
  test "PROJECT-08 req:1 each collaborator can only change their own failure alert setting" do
    viewer = insert(:user)
    admin = insert(:user)
    owner = insert(:user)
    project = project_with([{viewer, :viewer}, {admin, :admin}, {owner, :owner}])

    for {caller, target} <- [{viewer, admin}, {admin, viewer}, {owner, viewer}] do
      pat(caller)
      |> set_alerts(project.id, target.id, true)
      |> assert_problem(403, "forbidden")

      assert membership(project, target).failure_alert == false
    end
  end

  @tag story: "PROJECT-08", story_line: "cross:role.none"
  test "PROJECT-08 cross:role.none a non-collaborator is refused as if the project weren't there" do
    stranger = insert(:user)
    project = project_with([{insert(:user), :owner}])

    for project_id <- [project.id, Ecto.UUID.generate()] do
      pat(stranger)
      |> set_alerts(project_id, stranger.id, true)
      |> assert_problem(403, "forbidden")
    end

    refute Repo.get_by(ProjectUser, project_id: project.id, user_id: stranger.id)
  end

  @tag story: "PROJECT-08", story_line: "cross:auth.mfa_missing"
  test "PROJECT-08 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it" do
    viewer = insert(:user, mfa_enabled: false)

    project =
      project_with([{viewer, :viewer}, {insert(:user), :owner}], requires_mfa: true)

    pat(viewer)
    |> set_alerts(project.id, viewer.id, true)
    |> assert_problem(403, "forbidden")

    assert membership(project, viewer).failure_alert == false
  end

  @tag story: "PROJECT-08", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-08 cross:project.scheduled_for_deletion a viewer can't change alerts on a project scheduled for deletion" do
    viewer = insert(:user)
    project = scheduled_project_with([{viewer, :viewer}, {insert(:user), :owner}])

    pat(viewer)
    |> set_alerts(project.id, viewer.id, true)
    |> assert_problem(409, "scheduled_for_deletion")

    assert membership(project, viewer).failure_alert == false
  end
end
