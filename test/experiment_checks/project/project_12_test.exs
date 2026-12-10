Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project12Test do
  @moduledoc "PROJECT-12: Owner can delete a project."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  defp delete_project(conn, project),
    do: delete_path(conn, "/api/projects/#{project.id}")

  defp gone_or_scheduled?(project) do
    case Repo.get(Project, project.id) do
      nil -> true
      %Project{scheduled_deletion: at} -> not is_nil(at)
    end
  end

  defp emailed_addresses(acc \\ []) do
    receive do
      {:email, %Swoosh.Email{to: to}} ->
        emailed_addresses(Enum.map(to, fn {_name, addr} -> addr end) ++ acc)
    after
      0 -> acc
    end
  end

  @tag story: "PROJECT-12", story_line: "story"
  test "PROJECT-12 story an owner deletes a project" do
    owner = insert(:user)
    project = project_with([{owner, :owner}])

    conn = pat(owner) |> delete_project(project)

    assert conn.status == 204, "got #{conn.status}: #{conn.resp_body}"
    assert conn.resp_body == ""
    assert gone_or_scheduled?(project)
  end

  @tag story: "PROJECT-12", story_line: "req:1"
  test "PROJECT-12 req:1 deletion is scheduled; collaborators lose access and triggers stop at once" do
    owner = insert(:user)
    viewer = insert(:user)
    project = project_with([{owner, :owner}, {viewer, :viewer}])
    workflow = insert(:simple_workflow, project: project)
    [trigger | _] = Repo.preload(workflow, :triggers).triggers
    assert trigger.enabled

    conn = pat(owner) |> delete_project(project)
    assert conn.status == 204, "got #{conn.status}: #{conn.resp_body}"

    assert %Project{scheduled_deletion: at} = Repo.get(Project, project.id)
    refute is_nil(at)

    for member <- [owner, viewer] do
      pat(member)
      |> get_path("/api/projects/#{project.id}")
      |> assert_problem(409, "scheduled_for_deletion")
    end

    refute Repo.get!(Trigger, trigger.id).enabled
  end

  @tag story: "PROJECT-12", story_line: "req:2"
  test "PROJECT-12 req:2 every collaborator is emailed" do
    owner = insert(:user)
    admin = insert(:user)
    editor = insert(:user)
    viewer = insert(:user)

    project =
      project_with([{owner, :owner}, {admin, :admin}, {editor, :editor}, {viewer, :viewer}])

    conn = pat(owner) |> delete_project(project)
    assert conn.status == 204, "got #{conn.status}: #{conn.resp_body}"

    emailed = emailed_addresses()

    for member <- [owner, admin, editor, viewer] do
      assert member.email in emailed, "#{member.email} was not emailed"
    end
  end

  @tag story: "PROJECT-12", story_line: "scen:project.sandbox"
  test "PROJECT-12 scen:project.sandbox deleting a sandbox is immediate and takes its own sandboxes" do
    owner = insert(:user)
    parent = project_with([{owner, :owner}])
    sandbox = sandbox_of(parent, [{owner, :owner}])
    nested = sandbox_of(sandbox, [{owner, :owner}])

    conn = pat(owner) |> delete_project(sandbox)
    assert conn.status == 204, "got #{conn.status}: #{conn.resp_body}"

    assert gone_or_scheduled?(sandbox)
    assert gone_or_scheduled?(nested)
    assert %Project{scheduled_deletion: nil} = Repo.get(Project, parent.id)

    for gone <- [sandbox, nested] do
      conn = pat(owner) |> get_path("/api/projects/#{gone.id}")
      assert conn.status in [403, 404, 409], "got #{conn.status}: #{conn.resp_body}"
    end

    pat(owner) |> get_path("/api/projects/#{parent.id}") |> json_body(200)
  end

  @tag story: "PROJECT-12", story_line: "cross:role.none"
  test "PROJECT-12 cross:role.none a non-collaborator is refused as if the project weren't there" do
    project = check_role_none(&delete_project/2)
    assert %Project{scheduled_deletion: nil} = Repo.get(Project, project.id)
  end

  @tag story: "PROJECT-12", story_line: "cross:auth.mfa_missing"
  test "PROJECT-12 cross:auth.mfa_missing an owner without MFA is refused on a project that requires it" do
    {project, _owner} = check_mfa_missing(&delete_project/2, :owner)
    assert %Project{scheduled_deletion: nil} = Repo.get(Project, project.id)
  end

  @tag story: "PROJECT-12", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-12 cross:project.scheduled_for_deletion deleting a project already scheduled answers 409" do
    {project, _owner} = check_scheduled(&delete_project/2, :owner)
    assert Repo.get(Project, project.id)
  end

  @tag story: "PROJECT-12", story_line: "cross:auth.missing_grant"
  test "PROJECT-12 cross:auth.missing_grant a token without projects:write can't delete a project" do
    project = check_missing_grant(&delete_project/2)
    assert %Project{scheduled_deletion: nil} = Repo.get(Project, project.id)
  end
end
