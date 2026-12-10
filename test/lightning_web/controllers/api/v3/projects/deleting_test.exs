defmodule LightningWeb.API.V3.Projects.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers

  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp delete_project(conn, id), do: delete(conn, ~p"/api/v3/projects/#{id}")

  describe "deleting a main project" do
    test "the owner schedules it: triggers stop, every collaborator is emailed, and collaborators lose access",
         %{conn: conn} do
      [owner, editor] = insert_list(2, :user)

      project =
        insert(:project,
          name: "to-delete",
          project_users: [
            %{user: owner, role: :owner},
            %{user: editor, role: :editor}
          ]
        )

      workflow = insert(:simple_workflow, project: project)
      trigger = hd(workflow.triggers)
      Repo.update!(Ecto.Changeset.change(trigger, enabled: true))

      conn = conn |> with_pat(owner) |> delete_project(project.id)

      body = json_response(conn, 202)
      scheduled = Repo.reload!(project)

      assert %DateTime{} = scheduled.scheduled_deletion

      assert body["meta"] == %{
               "scheduled_deletion" =>
                 DateTime.to_iso8601(scheduled.scheduled_deletion)
             }

      assert body["data"]["id"] == project.id
      refute Repo.get!(Trigger, trigger.id).enabled

      sent =
        for _user <- [owner, editor] do
          assert_received {:email,
                           %{subject: "Project scheduled for deletion"} = email}

          email.to
        end

      assert Enum.sort(sent) ==
               Enum.sort(
                 for user <- [owner, editor],
                     do: [Swoosh.Email.Recipient.format(user)]
               )

      conn =
        build_conn()
        |> with_pat(editor)
        |> get(~p"/api/v3/projects/#{project.id}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end

    test "purging the scheduled project removes its sandboxes and workflows",
         %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      sandbox = insert(:project, parent: project)
      workflow = insert(:simple_workflow, project: project)

      conn |> with_pat(owner) |> delete_project(project.id) |> json_response(202)

      {:ok, _} = Projects.delete_project(Repo.reload!(project))

      refute Repo.get(Project, project.id)
      refute Repo.get(Project, sandbox.id)
      refute Repo.get(Lightning.Workflows.Workflow, workflow.id)
    end
  end

  describe "deleting a sandbox" do
    test "its owner deletes it at once, with its own sandboxes", %{conn: conn} do
      owner = insert(:user)
      parent = insert(:project, project_users: [%{user: owner, role: :owner}])

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: owner, role: :owner}]
        )

      child = insert(:project, parent: sandbox)

      conn = conn |> with_pat(owner) |> delete_project(sandbox.id)

      assert response(conn, 204) == ""
      refute Repo.get(Project, sandbox.id)
      refute Repo.get(Project, child.id)
      assert Repo.get(Project, parent.id)
    end
  end

  describe "who may reach it" do
    test "an admin, editor or stranger gets 403 for a real, unknown or malformed id, and nothing is scheduled",
         %{conn: conn} do
      [admin, editor, stranger] = insert_list(3, :user)

      project =
        insert(:project,
          project_users: [
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      for user <- [admin, editor, stranger],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(user) |> delete_project(id)
        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.reload!(project).scheduled_deletion == nil
    end

    test "a project already scheduled is 409", %{conn: conn} do
      owner = insert(:user)
      project = scheduled_project([%{user: owner, role: :owner}])

      conn = conn |> with_pat(owner) |> delete_project(project.id)
      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
