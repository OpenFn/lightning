defmodule LightningWeb.API.Sandboxes.ManagingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    root_admin = insert(:user)
    sandbox_admin = insert(:user)
    sandbox_editor = insert(:user)
    viewer = insert(:user)

    root =
      insert(:project,
        name: "root",
        project_users: [
          %{user_id: root_admin.id, role: :admin},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    sandbox =
      insert(:project,
        name: "staging",
        parent: root,
        project_users: [
          %{user_id: sandbox_admin.id, role: :owner},
          %{user_id: sandbox_editor.id, role: :editor},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     root_admin: root_admin,
     sandbox_admin: sandbox_admin,
     sandbox_editor: sandbox_editor,
     viewer: viewer,
     root: root,
     sandbox: sandbox}
  end

  describe "listing a project's sandboxes" do
    test "lists only live sandboxes the caller collaborates on", %{
      conn: conn,
      viewer: viewer,
      root: root,
      sandbox: sandbox
    } do
      insert(:project, name: "hidden", parent: root)

      insert(:project,
        name: "going",
        parent: root,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user_id: viewer.id, role: :viewer}]
      )

      insert(:project,
        name: "grandchild",
        parent: sandbox,
        project_users: [%{user_id: viewer.id, role: :viewer}]
      )

      body =
        conn
        |> assign_bearer(viewer)
        |> get(~p"/api/projects/#{root}/sandboxes?page_size=5")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [sandbox.id]
      assert body["meta"]["total_entries"] == 1
      assert body["meta"]["page_size"] == 5
    end

    test "a non-member, an unknown and a malformed project are refused alike",
         %{conn: conn, root: root} do
      stranger = insert(:user)

      for id <- [root.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> assign_bearer(stranger)
        |> get("/api/projects/#{id}/sandboxes")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "who may reach a project's sandboxes" do
    test "an admin who hasn't set up MFA on a project that requires it is refused",
         %{conn: conn} do
      short_of_mfa = insert(:user)

      root =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user_id: short_of_mfa.id, role: :admin}]
        )

      sandbox =
        insert(:project,
          parent: root,
          requires_mfa: true,
          project_users: [%{user_id: short_of_mfa.id, role: :owner}]
        )

      conn = assign_bearer(conn, short_of_mfa)

      conn
      |> get(~p"/api/projects/#{root}/sandboxes")
      |> assert_problem(403, :forbidden, [])

      conn
      |> put(~p"/api/projects/#{root}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "x"
      })
      |> assert_problem(403, :forbidden, [])

      conn
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "editing a sandbox" do
    test "a sandbox admin changes its name and colour", %{
      conn: conn,
      sandbox_admin: sandbox_admin,
      root: root,
      sandbox: sandbox
    } do
      body =
        conn
        |> assign_bearer(sandbox_admin)
        |> patch(~p"/api/projects/#{root}/sandboxes/#{sandbox}", %{
          "name" => "qa",
          "color" => "#112233"
        })
        |> json_response(200)

      assert body["data"]["attributes"]["name"] == "qa"
      assert %{name: "qa", color: "#112233"} = Repo.reload!(sandbox)
    end

    test "the root project's admin may edit it without being a member", %{
      conn: conn,
      root_admin: root_admin,
      root: root,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(root_admin)
      |> patch(~p"/api/projects/#{root}/sandboxes/#{sandbox}", %{"name" => "qa"})
      |> json_response(200)

      assert Repo.reload!(sandbox).name == "qa"
    end

    test "an editor of the sandbox is refused, and a permitted caller hears 404 for a missing one",
         %{
           conn: conn,
           sandbox_editor: sandbox_editor,
           root_admin: root_admin,
           root: root,
           sandbox: sandbox
         } do
      conn
      |> assign_bearer(sandbox_editor)
      |> patch(~p"/api/projects/#{sandbox.parent_id}/sandboxes/#{sandbox}", %{
        "name" => "qa"
      })
      |> assert_problem(403, :forbidden, [])

      conn
      |> assign_bearer(root_admin)
      |> patch(~p"/api/projects/#{root}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "qa"
      })
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "deleting a sandbox" do
    test "schedules it and its own sandboxes for deletion", %{
      conn: conn,
      sandbox_admin: sandbox_admin,
      sandbox: sandbox
    } do
      child = insert(:project, parent: sandbox)

      conn =
        conn
        |> assign_bearer(sandbox_admin)
        |> delete(~p"/api/projects/#{sandbox}")

      assert response(conn, 204) == ""
      assert Repo.reload!(sandbox).scheduled_deletion
      assert Repo.reload!(child).scheduled_deletion
    end

    test "the root project's admin may delete any sandbox in the workspace", %{
      conn: conn,
      root_admin: root_admin,
      sandbox: sandbox
    } do
      grandchild = insert(:project, parent: sandbox)

      conn
      |> assign_bearer(root_admin)
      |> delete(~p"/api/projects/#{grandchild}")
      |> response(204)

      assert Repo.reload!(grandchild).scheduled_deletion
    end

    test "an editor is refused, and a scheduled sandbox is 409", %{
      conn: conn,
      sandbox_editor: sandbox_editor,
      sandbox_admin: sandbox_admin,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(sandbox_editor)
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(403, :forbidden, [])

      conn
      |> assign_bearer(sandbox_admin)
      |> delete(~p"/api/projects/#{sandbox}")

      conn
      |> assign_bearer(sandbox_admin)
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  describe "restoring a sandbox" do
    test "an admin cancels its scheduled deletion", %{
      conn: conn,
      sandbox_admin: sandbox_admin,
      sandbox: sandbox
    } do
      {:ok, _} =
        Lightning.Projects.Sandboxes.schedule_sandbox_deletion(
          sandbox,
          sandbox_admin
        )

      body =
        conn
        |> assign_bearer(sandbox_admin)
        |> delete(~p"/api/projects/#{sandbox}/scheduled_deletion")
        |> json_response(200)

      assert body["data"]["id"] == sandbox.id
      refute Repo.reload!(sandbox).scheduled_deletion
    end

    test "one not scheduled is 404, and a viewer is refused", %{
      conn: conn,
      sandbox_admin: sandbox_admin,
      viewer: viewer,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(sandbox_admin)
      |> delete(~p"/api/projects/#{sandbox}/scheduled_deletion")
      |> assert_problem(404, :not_found, [])

      {:ok, _} = Projects.schedule_project_deletion(sandbox)

      conn
      |> assign_bearer(viewer)
      |> delete(~p"/api/projects/#{sandbox}/scheduled_deletion")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
