defmodule LightningWeb.API.Admin.ProjectsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query
  import Swoosh.TestAssertions

  alias Lightning.Auditing.Audit
  alias Lightning.Projects.Project
  alias Lightning.Repo

  setup %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> with_pat(superuser),
      superuser: superuser
    }
  end

  describe "ADMIN-05 listing every project" do
    test "a superuser lists every live top-level project, member or not", %{
      conn: conn
    } do
      a = insert(:project, name: "a-project")

      b =
        insert(:project,
          name: "b-project",
          project_users: [%{user: insert(:user)}]
        )

      insert(:project, name: "c-sandbox", parent: a)
      insert(:project, name: "d-gone", scheduled_deletion: DateTime.utc_now())

      ids =
        conn
        |> get(~p"/api/projects?page_size=100")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [a.id, b.id]
    end

    test "a person who isn't a superuser still lists only their own", %{} do
      person = insert(:user)
      own = insert(:project, project_users: [%{user: person, role: :owner}])
      insert(:project)

      ids =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(person)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [own.id]
    end
  end

  describe "ADMIN-06 creating a project for other users" do
    test "a superuser creates a project owned by someone else", %{conn: conn} do
      owner = insert(:user)
      id = Ecto.UUID.generate()

      conn =
        put(conn, ~p"/api/projects/#{id}", %{
          name: "for-ada",
          members: [%{email: owner.email, role: "owner"}],
          notify: false
        })

      assert %{"data" => %{"id" => ^id}} = json_response(conn, 201)
      assert [{owner.email, :owner}] == members_of(id)
    end

    test "the service account creates one too" do
      {conn, _account} =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_service_account(["projects:write"])

      owner = insert(:user)
      id = Ecto.UUID.generate()

      conn =
        put(conn, ~p"/api/projects/#{id}", %{
          name: "for-grace",
          members: [%{email: owner.email, role: "owner"}],
          notify: false
        })

      assert json_response(conn, 201)
    end
  end

  describe "ADMIN-07 editing any project" do
    test "a superuser who isn't a member reads and renames a project", %{
      conn: conn,
      superuser: superuser
    } do
      project =
        insert(:project, name: "before", project_users: [%{user: insert(:user)}])

      assert %{"data" => %{"id" => _}} =
               conn |> get(~p"/api/projects/#{project.id}") |> json_response(200)

      conn = put(conn, ~p"/api/projects/#{project.id}", %{name: "after"})

      assert %{"data" => %{"attributes" => %{"name" => "after"}}} =
               json_response(conn, 200)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^project.id and a.event == "name_updated" and
                     a.actor_id == ^superuser.id
             )
    end

    test "a project being deleted answers 409", %{conn: conn} do
      project = insert(:project, scheduled_deletion: DateTime.utc_now())

      assert_problem(
        put(conn, ~p"/api/projects/#{project.id}", %{name: "after"}),
        409,
        :scheduled_for_deletion,
        []
      )
    end
  end

  describe "ADMIN-08 scheduling a project for deletion" do
    test "a superuser schedules any project, members are emailed, and it is audited",
         %{conn: conn, superuser: superuser} do
      member = insert(:user)
      project = insert(:project, project_users: [%{user: member, role: :owner}])

      conn1 = delete(conn, ~p"/api/projects/#{project.id}")
      assert response(conn1, 204) == ""

      assert %Project{scheduled_deletion: %DateTime{}} = Repo.reload!(project)

      assert_email_sent(fn email ->
        assert [{_, address}] = email.to
        address == member.email
      end)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^project.id and
                     a.event == "deletion_scheduled" and
                     a.actor_id == ^superuser.id
             )

      conn2 = delete(conn, ~p"/api/projects/#{project.id}")
      assert_problem(conn2, 409, :scheduled_for_deletion, [])
    end

    test "an owner schedules their own project; an admin can't", %{} do
      owner = insert(:user)
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      base = put_req_header(build_conn(), "accept", "application/json")

      assert_problem(
        base |> with_pat(admin) |> delete(~p"/api/projects/#{project.id}"),
        403,
        :forbidden,
        []
      )

      assert base
             |> with_pat(owner)
             |> delete(~p"/api/projects/#{project.id}")
             |> response(204)
    end

    test "a superuser cancels a scheduled deletion; one not scheduled is 404; owners can't",
         %{conn: conn, superuser: superuser} do
      owner = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: owner, role: :owner}]
        )

      assert_problem(
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(owner)
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion"),
        403,
        :forbidden,
        []
      )

      conn1 = delete(conn, ~p"/api/projects/#{project.id}/scheduled_deletion")
      assert %{"data" => %{"id" => _}} = json_response(conn1, 200)
      assert %Project{scheduled_deletion: nil} = Repo.reload!(project)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^project.id and
                     a.event == "deletion_cancelled" and
                     a.actor_id == ^superuser.id
             )

      conn2 = delete(conn, ~p"/api/projects/#{project.id}/scheduled_deletion")
      assert_problem(conn2, 404, :not_found, [])

      conn3 =
        delete(
          conn,
          ~p"/api/projects/#{Ecto.UUID.generate()}/scheduled_deletion"
        )

      assert_problem(conn3, 404, :not_found, [])
    end

    test "the service account needs projects:write" do
      {conn, _account} =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_service_account(["users:read"])

      project = insert(:project)
      conn = delete(conn, ~p"/api/projects/#{project.id}")
      assert_problem(conn, 403, :insufficient_scope)
    end
  end
end
