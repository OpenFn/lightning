defmodule LightningWeb.API.V3.Projects.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  defp delete_project(conn, user, project),
    do:
      conn
      |> assign_bearer(user)
      |> delete(~p"/api/v3/projects/#{project.id}")

  setup do
    owner = insert(:user)
    admin = insert(:user)
    editor = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    workflow = insert(:simple_workflow, project: project)

    %{
      owner: owner,
      admin: admin,
      editor: editor,
      project: project,
      workflow: workflow
    }
  end

  test "the owner schedules a main project for deletion, its triggers stop and every collaborator is emailed",
       %{
         conn: conn,
         owner: owner,
         admin: admin,
         editor: editor,
         project: project,
         workflow: workflow
       } do
    Trigger
    |> Repo.get_by!(workflow_id: workflow.id)
    |> Ecto.Changeset.change(enabled: true)
    |> Repo.update!()

    conn = delete_project(conn, owner, project)

    body = json_response(conn, 202)
    assert body["data"]["id"] == project.id
    assert body["meta"]["scheduled_deletion"]

    assert %Project{scheduled_deletion: %DateTime{}} =
             Repo.get!(Project, project.id)

    refute Repo.get_by!(Trigger, workflow_id: workflow.id).enabled

    recipients =
      for _ <- 1..3 do
        assert_received {:email,
                         %{
                           subject: "Project scheduled for deletion",
                           to: [{_name, email}]
                         }}

        email
      end

    assert Enum.sort(recipients) ==
             Enum.sort([owner.email, admin.email, editor.email])
  end

  test "collaborators lose access at once", %{
    conn: conn,
    owner: owner,
    editor: editor,
    project: project
  } do
    conn |> delete_project(owner, project) |> json_response(202)

    build_conn()
    |> assign_bearer(editor)
    |> get(~p"/api/v3/projects/#{project.id}")
    |> assert_problem(409, :scheduled_for_deletion)
  end

  test "an admin or editor is refused and nothing changes",
       %{conn: conn, admin: admin, editor: editor, project: project} do
    for user <- [admin, editor] do
      conn |> delete_project(user, project) |> assert_problem(403, :forbidden)
    end

    assert %Project{scheduled_deletion: nil} = Repo.get!(Project, project.id)
  end

  test "a non-collaborator is refused, as for a project that doesn't exist",
       %{conn: conn, project: project} do
    stranger = insert(:user)
    conn |> delete_project(stranger, project) |> assert_problem(403, :forbidden)

    build_conn()
    |> delete_project(stranger, %{id: Ecto.UUID.generate()})
    |> assert_problem(403, :forbidden)
  end

  test "a project already scheduled for deletion is refused to its owner",
       %{conn: conn, owner: owner, project: project} do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    conn
    |> delete_project(owner, project)
    |> assert_problem(409, :scheduled_for_deletion)
  end

  test "a sandbox is deleted at once with its own sandboxes", %{
    conn: conn,
    owner: owner,
    project: project
  } do
    sandbox =
      insert(:project,
        parent: project,
        project_users: [%{user: owner, role: :owner}]
      )

    nested =
      insert(:project,
        parent: sandbox,
        project_users: [%{user: owner, role: :owner}]
      )

    conn = delete_project(conn, owner, sandbox)
    assert response(conn, 204) == ""

    refute Repo.get(Project, sandbox.id)
    refute Repo.get(Project, nested.id)
    assert Repo.get(Project, project.id)
  end

  test "purging a scheduled project removes its sandboxes and workflows",
       %{conn: conn, owner: owner, project: project, workflow: workflow} do
    sandbox =
      insert(:project,
        parent: project,
        project_users: [%{user: owner, role: :owner}]
      )

    conn |> delete_project(owner, project) |> json_response(202)

    {:ok, _} = Lightning.Projects.delete_project(Repo.get!(Project, project.id))

    refute Repo.get(Project, project.id)
    refute Repo.get(Project, sandbox.id)
    refute Repo.get(Lightning.Workflows.Workflow, workflow.id)
  end

  test "a token without projects:write is refused", %{
    conn: conn,
    project: project
  } do
    {conn, _account} = with_service_account(conn, ["credentials:write"])

    conn
    |> delete(~p"/api/v3/projects/#{project.id}")
    |> assert_problem(403, :insufficient_scope)
  end

  test "a member who hasn't set up MFA on a project that requires it is refused",
       %{conn: conn, owner: owner, project: project} do
    project |> Ecto.Changeset.change(requires_mfa: true) |> Repo.update!()

    conn |> delete_project(owner, project) |> assert_problem(403, :forbidden)
    assert %Project{scheduled_deletion: nil} = Repo.get!(Project, project.id)
  end
end
