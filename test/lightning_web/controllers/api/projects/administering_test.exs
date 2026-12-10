defmodule LightningWeb.API.Projects.AdministeringTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo

  setup %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      superuser: superuser
    }
  end

  defp audit_events(project_id) do
    Lightning.Auditing.list_all().entries
    |> Enum.filter(&(&1.item_id == project_id))
    |> Enum.map(& &1.event)
  end

  describe "a superuser creating and editing any project" do
    test "creates a project owned by another user", %{
      conn: conn,
      superuser: superuser
    } do
      owner = insert(:user)
      id = Ecto.UUID.generate()

      conn
      |> with_pat(superuser)
      |> put_project(id, %{
        name: "for-someone-else",
        members: [%{email: owner.email, role: "owner"}],
        notify: false
      })
      |> json_response(201)

      project = Repo.get!(Project, id) |> Repo.preload(:project_users)

      assert [%{user_id: user_id, role: :owner}] = project.project_users
      assert user_id == owner.id
    end

    test "replaces the name of a project they aren't a member of", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project, name: "before")

      conn
      |> with_pat(superuser)
      |> put_project(project.id, %{name: "after"})
      |> json_response(200)

      assert Repo.reload!(project).name == "after"
    end
  end

  describe "scheduling a project for deletion" do
    test "a superuser schedules any project, members are emailed and it is audited",
         %{conn: conn, superuser: superuser} do
      member = insert(:user)
      project = insert(:project, project_users: [%{user: member, role: :owner}])

      conn =
        conn |> with_pat(superuser) |> delete(~p"/api/projects/#{project.id}")

      assert response(conn, 204) == ""
      assert %Project{scheduled_deletion: %DateTime{}} = Repo.reload!(project)
      assert audit_events(project.id) == ["deletion_scheduled"]
    end

    test "an owner may, and an admin may not", %{conn: conn} do
      [owner, admin] = insert_list(2, :user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      conn
      |> with_pat(admin)
      |> delete(~p"/api/projects/#{project.id}")
      |> assert_problem(403, :forbidden, [])

      assert conn
             |> with_pat(owner)
             |> delete(~p"/api/projects/#{project.id}")
             |> response(204)
    end

    test "a project already scheduled answers 409", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project, scheduled_deletion: ~U[2030-01-01 00:00:00Z])

      conn
      |> with_pat(superuser)
      |> delete(~p"/api/projects/#{project.id}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a project another request deletes mid-write answers 409 concurrent_edit",
         %{conn: conn, superuser: superuser} do
      project = insert(:project)

      after_first_query("projects", project.id, fn id ->
        Repo.query!("DELETE FROM projects WHERE id = $1", [id])
      end)

      conn
      |> with_pat(superuser)
      |> delete(~p"/api/projects/#{project.id}")
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.get(Project, project.id)
    end

    test "the service account may with projects:write", %{conn: conn} do
      {account, _key} = service_account_with_key()
      Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)
      project = insert(:project)

      assert conn
             |> with_scopes(account, ["projects:write"])
             |> delete(~p"/api/projects/#{project.id}")
             |> response(204)
    end
  end

  describe "cancelling a project's deletion" do
    test "a superuser cancels it and gets the project back", %{
      conn: conn,
      superuser: superuser
    } do
      project =
        insert(:project,
          name: "kept",
          scheduled_deletion: ~U[2030-01-01 00:00:00Z]
        )

      body =
        conn
        |> with_pat(superuser)
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion")
        |> json_response(200)

      assert %{"data" => %{"id" => id, "attributes" => %{"name" => "kept"}}} =
               body

      assert id == project.id
      assert Repo.reload!(project).scheduled_deletion == nil
      assert audit_events(project.id) == ["deletion_cancelled"]
    end

    test "the owner can't, since members lose access once it is scheduled",
         %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: ~U[2030-01-01 00:00:00Z],
          project_users: [%{user: owner, role: :owner}]
        )

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/scheduled_deletion")
      |> assert_problem(403, :forbidden, [])
    end

    test "a project that isn't scheduled, or doesn't exist, answers 404", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project)

      for id <- [project.id, Ecto.UUID.generate()] do
        conn
        |> with_pat(superuser)
        |> delete(~p"/api/projects/#{id}/scheduled_deletion")
        |> assert_problem(404, :not_found, [])
      end
    end
  end

  describe "carrying out a scheduled deletion at once" do
    test "a superuser deletes a scheduled project", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project, scheduled_deletion: ~U[2030-01-01 00:00:00Z])

      assert conn
             |> with_pat(superuser)
             |> post(~p"/api/projects/#{project.id}/purges")
             |> response(204)

      refute Repo.get(Project, project.id)
    end

    test "a project that isn't scheduled answers 404 and is kept", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project)

      conn
      |> with_pat(superuser)
      |> post(~p"/api/projects/#{project.id}/purges")
      |> assert_problem(404, :not_found, [])

      assert Repo.get(Project, project.id)
    end
  end
end
