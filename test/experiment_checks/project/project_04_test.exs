Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project04Test do
  @moduledoc "PROJECT-04: Admin can require multi-factor authentication for a project."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  defp require_mfa(conn, project, value \\ true),
    do:
      json(conn, "PUT", "/api/projects/#{project.id}/mfa_requirement", %{
        "requires_mfa" => value
      })

  @tag story: "PROJECT-04", story_line: "story"
  test "PROJECT-04 story an admin requires MFA for a project" do
    admin = mfa_user()
    project = project_with([{admin, :admin}, {mfa_user(), :owner}])

    body = pat(admin) |> require_mfa(project) |> json_body(200)

    assert body["data"]["id"] == project.id
    assert reload(project).requires_mfa == true
  end

  @tag story: "PROJECT-04", story_line: "req:1"
  test "PROJECT-04 req:1 collaborators without MFA are kept out until they set it up" do
    admin = mfa_user()
    without_mfa = insert(:user, mfa_enabled: false)
    with_mfa = mfa_user()

    project =
      project_with([
        {admin, :owner},
        {without_mfa, :viewer},
        {with_mfa, :viewer}
      ])

    # Before the requirement, the member without MFA can read the project.
    pat(without_mfa) |> get_path("/api/projects/#{project.id}") |> json_body(200)

    pat(admin) |> require_mfa(project) |> json_body(200)

    pat(without_mfa)
    |> get_path("/api/projects/#{project.id}")
    |> assert_problem(403, "forbidden")

    pat(with_mfa) |> get_path("/api/projects/#{project.id}") |> json_body(200)

    # Once they set up MFA they get back in.
    without_mfa
    |> Ecto.Changeset.change(mfa_enabled: true)
    |> Lightning.Repo.update!()

    insert(:user_totp, user: without_mfa)

    pat(reload(without_mfa))
    |> get_path("/api/projects/#{project.id}")
    |> json_body(200)
  end

  @tag story: "PROJECT-04", story_line: "scen:project.sandbox"
  test "PROJECT-04 scen:project.sandbox the MFA requirement can't be changed in a sandbox" do
    owner = mfa_user()
    parent = project_with([{owner, :owner}])
    sandbox = sandbox_of(parent, [{owner, :owner}])

    pat(owner)
    |> require_mfa(sandbox)
    |> assert_invalid_entry("not_allowed", "#/requires_mfa")

    assert reload(sandbox).requires_mfa == false
  end

  @tag story: "PROJECT-04", story_line: "cross:role.none"
  test "PROJECT-04 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&require_mfa/2)
    assert reload(project).requires_mfa == false
  end

  @tag story: "PROJECT-04", story_line: "cross:auth.mfa_missing"
  test "PROJECT-04 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    {project, _admin} = check_mfa_missing(&require_mfa(&1, &2, false), :admin)
    assert reload(project).requires_mfa == true
  end

  @tag story: "PROJECT-04", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-04 cross:project.scheduled_for_deletion an admin can't change MFA on a project scheduled for deletion" do
    {project, _admin} = check_scheduled(&require_mfa/2, :admin)
    assert reload(project).requires_mfa == false
  end

  @tag story: "PROJECT-04", story_line: "cross:auth.missing_grant"
  test "PROJECT-04 cross:auth.missing_grant a token without projects:write can't change MFA" do
    project = check_missing_grant(&require_mfa/2)
    assert reload(project).requires_mfa == false
  end
end
