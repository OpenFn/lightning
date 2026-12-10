Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project09Test do
  @moduledoc "PROJECT-09: Viewer can choose how often they get a project's digest email."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  defp set_digest(conn, project_id, user_id, digest),
    do:
      json(
        conn,
        "PUT",
        "/api/projects/#{project_id}/members/#{user_id}/notifications",
        %{"failure_alert" => false, "digest" => digest}
      )

  defp membership(project, user),
    do: Repo.get_by!(ProjectUser, project_id: project.id, user_id: user.id)

  @tag story: "PROJECT-09", story_line: "story"
  test "PROJECT-09 story a viewer chooses how often they get the project's digest" do
    viewer = insert(:user)
    project = project_with([{viewer, :viewer}, {insert(:user), :owner}])

    for digest <- ~w(daily weekly monthly never) do
      body = pat(viewer) |> set_digest(project.id, viewer.id, digest) |> json_body(200)
      assert body["data"]["id"] == viewer.id
      assert body["data"]["attributes"]["digest"] == digest
      assert to_string(membership(project, viewer).digest) == digest
    end
  end

  @tag story: "PROJECT-09", story_line: "req:1"
  test "PROJECT-09 req:1 each collaborator can only change their own digest setting" do
    viewer = insert(:user)
    admin = insert(:user)
    owner = insert(:user)
    project = project_with([{viewer, :viewer}, {admin, :admin}, {owner, :owner}])

    for {caller, target} <- [{viewer, admin}, {admin, viewer}, {owner, viewer}] do
      pat(caller)
      |> set_digest(project.id, target.id, "daily")
      |> assert_problem(403, "forbidden")

      assert membership(project, target).digest == :never
    end
  end

  @tag story: "PROJECT-09", story_line: "cross:role.none"
  test "PROJECT-09 cross:role.none a non-collaborator is refused as if the project weren't there" do
    stranger = insert(:user)
    project = project_with([{insert(:user), :owner}])

    for project_id <- [project.id, Ecto.UUID.generate()] do
      pat(stranger)
      |> set_digest(project_id, stranger.id, "daily")
      |> assert_problem(403, "forbidden")
    end

    refute Repo.get_by(ProjectUser, project_id: project.id, user_id: stranger.id)
  end

  @tag story: "PROJECT-09", story_line: "cross:auth.mfa_missing"
  test "PROJECT-09 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it" do
    viewer = insert(:user, mfa_enabled: false)

    project =
      project_with([{viewer, :viewer}, {insert(:user), :owner}], requires_mfa: true)

    pat(viewer)
    |> set_digest(project.id, viewer.id, "daily")
    |> assert_problem(403, "forbidden")

    assert membership(project, viewer).digest == :never
  end

  @tag story: "PROJECT-09", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-09 cross:project.scheduled_for_deletion a viewer can't change their digest on a project scheduled for deletion" do
    viewer = insert(:user)
    project = scheduled_project_with([{viewer, :viewer}, {insert(:user), :owner}])

    pat(viewer)
    |> set_digest(project.id, viewer.id, "daily")
    |> assert_problem(409, "scheduled_for_deletion")

    assert membership(project, viewer).digest == :never
  end
end
