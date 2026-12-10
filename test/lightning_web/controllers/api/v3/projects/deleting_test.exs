defmodule LightningWeb.API.V3.Projects.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    user
  end

  describe "deleting a main project" do
    test "the owner schedules it: triggers stop, collaborators are emailed and lose access",
         %{conn: conn} do
      project = insert(:project)
      owner = member(project, :owner)
      editor = member(project, :editor)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow, enabled: true)

      conn = conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{project}")

      assert response(conn, 202) == ""

      assert %{scheduled_deletion: %DateTime{}} =
               Projects.get_project(project.id)

      refute Repo.reload!(trigger).enabled

      for user <- [owner, editor] do
        email = user.email

        assert_received {:email,
                         %{
                           to: [{_name, ^email}],
                           subject: "Project scheduled for deletion"
                         }}
      end

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(editor)
        |> get(~p"/api/v3/projects/#{project}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end

    test "refuses an admin, an editor, a viewer and a non-member with 403", %{
      conn: conn
    } do
      project = insert(:project)
      member(project, :owner)

      callers =
        for(role <- [:admin, :editor, :viewer], do: member(project, role)) ++
          [insert(:user)]

      for user <- callers do
        conn =
          conn |> with_pat(user) |> delete(~p"/api/v3/projects/#{project}")

        assert_problem(conn, 403, :forbidden, [])
      end

      assert Projects.get_project(project.id).scheduled_deletion == nil
    end

    test "a project already scheduled answers 409", %{conn: conn} do
      owner = insert(:user)
      project = scheduled_project([%{user: owner, role: :owner}])

      conn = conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{project}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end

  describe "deleting a sandbox" do
    test "is immediate and takes its own sandboxes", %{conn: conn} do
      parent = insert(:project)
      sandbox = insert(:project, parent: parent)
      owner = member(sandbox, :owner)
      child = insert(:project, parent: sandbox)

      conn = conn |> with_pat(owner) |> delete(~p"/api/v3/projects/#{sandbox}")

      assert response(conn, 204) == ""
      assert Projects.get_project(sandbox.id) == nil
      assert Projects.get_project(child.id) == nil
      assert Projects.get_project(parent.id)
    end
  end
end
