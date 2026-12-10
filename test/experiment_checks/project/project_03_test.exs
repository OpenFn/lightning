Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project03Test do
  @moduledoc "PROJECT-03: Admin can edit a project's name and description."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  @body %{"name" => "renamed-project", "description" => "a new description"}

  defp edit(conn, project, body \\ @body),
    do: json(conn, "PUT", "/api/projects/#{project.id}", body)

  @tag story: "PROJECT-03", story_line: "story"
  test "PROJECT-03 story an admin edits a project's name and description" do
    admin = insert(:user)

    project =
      project_with([{admin, :admin}, {insert(:user), :owner}],
        name: "before",
        description: "old"
      )

    body = pat(admin) |> edit(project) |> json_body(200)

    assert body["data"]["id"] == project.id
    assert body["data"]["attributes"]["name"] == "renamed-project"
    assert body["data"]["attributes"]["description"] == "a new description"

    project = reload(project)
    assert project.name == "renamed-project"
    assert project.description == "a new description"
  end

  @tag story: "PROJECT-03", story_line: "scen:project.sandbox"
  test "PROJECT-03 scen:project.sandbox changes stay with the sandbox; a merge does not carry them" do
    owner = insert(:user)

    parent =
      project_with([{owner, :owner}], name: "parent-project", description: "parent")

    sandbox =
      sandbox_of(parent, [{owner, :owner}],
        name: "sandbox-before",
        description: "sandbox"
      )

    insert(:simple_workflow, project: sandbox)

    pat(owner)
    |> edit(sandbox, %{"name" => "sandbox-after", "description" => "edited"})
    |> json_body(200)

    assert reload(sandbox).name == "sandbox-after"
    assert reload(sandbox).description == "edited"
    assert reload(parent).name == "parent-project"
    assert reload(parent).description == "parent"

    pat(owner)
    |> json(
      "POST",
      "/api/projects/#{parent.id}/sandboxes/#{sandbox.id}/merges",
      %{}
    )
    |> json_body(201)

    parent = reload(parent)
    assert parent.name == "parent-project"
    assert parent.description == "parent"
  end

  @tag story: "PROJECT-03", story_line: "cross:role.none"
  test "PROJECT-03 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&edit/2)
    refute reload(project).name == "renamed-project"
  end

  @tag story: "PROJECT-03", story_line: "cross:auth.mfa_missing"
  test "PROJECT-03 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    {project, _admin} = check_mfa_missing(&edit/2, :admin)
    refute reload(project).name == "renamed-project"
  end

  @tag story: "PROJECT-03", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-03 cross:project.scheduled_for_deletion an admin can't edit a project scheduled for deletion" do
    {project, _admin} = check_scheduled(&edit/2, :admin)
    refute reload(project).name == "renamed-project"
  end

  @tag story: "PROJECT-03", story_line: "cross:auth.missing_grant"
  test "PROJECT-03 cross:auth.missing_grant a token without projects:write can't edit a project" do
    project = check_missing_grant(&edit/2)
    refute reload(project).name == "renamed-project"
  end
end
