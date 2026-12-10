defmodule LightningWeb.API.V3.Projects.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp project_with(roles, attrs \\ []) do
    users = Enum.map(roles, fn _ -> insert(:user) end)

    project =
      insert(
        :project,
        Keyword.merge(
          [
            project_users:
              Enum.zip_with(users, roles, &%{user_id: &1.id, role: &2})
          ],
          attrs
        )
      )

    {project, users}
  end

  describe "deleting a project in main" do
    test "schedules it, turns its triggers off and emails every collaborator",
         %{conn: conn} do
      {project, [owner, editor]} = project_with([:owner, :editor])
      workflow = insert(:workflow, project: project)

      trigger =
        insert(:trigger, workflow: workflow, type: :webhook, enabled: true)

      conn =
        conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{project.id}")

      assert %{"data" => %{"id" => id, "type" => "projects"}} =
               json_response(conn, 202)

      assert id == project.id
      assert Repo.get!(Project, project.id).scheduled_deletion
      refute Repo.get!(Trigger, trigger.id).enabled

      recipients =
        for _ <- 1..2 do
          assert_received {:email,
                           %{subject: "Project scheduled for deletion"} = email}

          [{_name, address}] = email.to
          address
        end

      assert Enum.sort(recipients) == Enum.sort([owner.email, editor.email])
    end

    test "collaborators lose access at once: the project answers 409 scheduled_for_deletion",
         %{conn: conn} do
      {project, [owner, editor]} = project_with([:owner, :editor])

      conn
      |> with_pat(owner)
      |> delete(~p"/api/v3/projects/#{project.id}")
      |> json_response(202)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(editor)
        |> get(~p"/api/v3/projects/#{project.id}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end

  describe "deleting a sandbox" do
    test "removes it and its own sandboxes at once", %{conn: conn} do
      {parent, [owner]} = project_with([:owner])

      {sandbox, _} =
        project_with([],
          parent: parent,
          project_users: [%{user_id: owner.id, role: :owner}]
        )

      child = insert(:project, parent: sandbox)

      conn =
        conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{sandbox.id}")

      assert response(conn, 204) == ""
      refute Repo.get(Project, sandbox.id)
      refute Repo.get(Project, child.id)
      assert Repo.get(Project, parent.id)
    end
  end

  describe "who may reach it" do
    test "an admin, an editor, a viewer and a non-member get 403, for an existing, unknown or malformed id",
         %{conn: conn} do
      {project, [_owner, admin, editor, viewer]} =
        project_with([:owner, :admin, :editor, :viewer])

      outsider = insert(:user)

      for caller <- [admin, editor, viewer, outsider],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(caller) |> delete(~p"/api/v3/projects/#{id}")
        assert_problem(conn, 403, :forbidden, [])
      end

      refute Repo.get!(Project, project.id).scheduled_deletion
    end

    test "a project already scheduled for deletion is 409", %{conn: conn} do
      {project, [owner]} =
        project_with([:owner], scheduled_deletion: DateTime.utc_now(:second))

      conn =
        conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{project.id}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
