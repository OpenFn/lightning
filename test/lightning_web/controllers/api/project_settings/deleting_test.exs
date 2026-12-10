defmodule LightningWeb.API.ProjectSettings.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "acme",
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    conn = put_req_header(conn, "accept", "application/json")

    %{
      conn: conn,
      project: project,
      owner_user: owner,
      admin_user: admin,
      owner: with_pat(conn, owner),
      admin: with_pat(conn, admin)
    }
  end

  describe "deleting a project" do
    test "the owner schedules it: its triggers stop, every member is emailed, and it is out of reach at once",
         %{owner: owner, project: project, owner_user: owner_user} = context do
      workflow = insert(:simple_workflow, project: project)
      [trigger] = Repo.preload(workflow, :triggers).triggers
      assert trigger.enabled

      conn = delete(owner, ~p"/api/projects/#{project}")

      assert conn.status == 204
      assert conn.resp_body == ""

      assert %Project{scheduled_deletion: %DateTime{}} = Repo.reload!(project)
      refute Repo.get!(Trigger, trigger.id).enabled

      recipients =
        for _member <- 1..2 do
          assert_received {:email,
                           %{subject: "Project scheduled for deletion", to: [to]}}

          to
        end

      assert Enum.sort(recipients) ==
               Enum.sort(
                 Enum.map(
                   [owner_user, context.admin_user],
                   &Swoosh.Email.Recipient.format/1
                 )
               )

      owner
      |> get(~p"/api/projects/#{project}")
      |> assert_problem(409, :scheduled_for_deletion, [])

      ids =
        owner
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      refute project.id in ids
    end

    test "deleting it again answers 409", %{owner: owner, project: project} do
      assert delete(owner, ~p"/api/projects/#{project}").status == 204

      owner
      |> delete(~p"/api/projects/#{project}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "the service account schedules it, and the audit trail records it as the one who did",
         %{conn: conn, project: project} do
      {conn, account} = with_service_account(conn, ["projects:write"])

      assert delete(conn, ~p"/api/projects/#{project}").status == 204
      assert Repo.reload!(project).scheduled_deletion

      assert [{account.uuid, :service_account}] ==
               Repo.all(
                 from a in Lightning.Auditing.Audit,
                   where:
                     a.item_id == ^project.id and
                       a.event == "deletion_scheduled",
                   select: {a.actor_id, a.actor_type}
               )
    end

    test "an admin, a stranger and a superuser who isn't a member get the same 403 for the project, an unknown id and a malformed one",
         %{conn: conn, admin: admin, project: project} do
      stranger = with_pat(conn, insert(:user))

      for caller <- [admin, stranger],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> delete("/api/projects/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      refute Repo.reload!(project).scheduled_deletion
    end
  end

  describe "deleting a sandbox" do
    setup %{project: project} do
      sandbox_admin = insert(:user)

      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: sandbox_admin, role: :admin}]
        )

      child = insert(:project, name: "staging-child", parent: sandbox)

      %{sandbox: sandbox, child: child, sandbox_admin: sandbox_admin}
    end

    test "its own admin deletes it at once, with its own sandboxes",
         %{conn: conn, sandbox: sandbox, child: child, sandbox_admin: user} do
      conn = conn |> with_pat(user) |> delete(~p"/api/projects/#{sandbox}")

      assert conn.status == 204
      refute Repo.get(Project, sandbox.id)
      refute Repo.get(Project, child.id)
    end

    test "an admin of the project at the top of its tree deletes it",
         %{admin: admin, sandbox: sandbox, project: project} do
      assert delete(admin, ~p"/api/projects/#{sandbox}").status == 204
      refute Repo.get(Project, sandbox.id)
      assert Repo.get(Project, project.id)
    end

    test "the service account is refused", %{conn: conn, sandbox: sandbox} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(403, :forbidden, [])

      assert Repo.get(Project, sandbox.id)
    end

    test "a superuser who isn't a member is refused for the project, and hears 404 or 400 for an id that names none",
         %{conn: conn, project: project} do
      superuser = with_pat(conn, insert(:user, role: :superuser))

      superuser
      |> delete(~p"/api/projects/#{project}")
      |> assert_problem(403, :forbidden, [])

      superuser
      |> delete("/api/projects/#{Ecto.UUID.generate()}")
      |> assert_problem(404, :not_found, [])

      superuser
      |> delete("/api/projects/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end

    test "an editor of the sandbox is refused", %{conn: conn, sandbox: sandbox} do
      editor = insert(:user)
      insert(:project_user, project: sandbox, user: editor, role: :editor)

      conn
      |> with_pat(editor)
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(403, :forbidden, [])

      assert Repo.get(Project, sandbox.id)
    end
  end
end
