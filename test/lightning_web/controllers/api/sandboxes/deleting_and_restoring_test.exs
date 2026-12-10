defmodule LightningWeb.API.Sandboxes.DeletingAndRestoringTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(project, user, role) do
    insert(:project_user, project: project, user: user, role: role)
    project
  end

  defp scheduled?(project),
    do: not is_nil(Projects.get_project!(project.id).scheduled_deletion)

  describe "SANDBOX-05 DELETE /api/projects/:id on a sandbox" do
    test "a sandbox admin schedules it, and its own sandboxes go too", %{
      conn: conn
    } do
      admin = insert(:user)
      root = insert(:project)
      sandbox = insert(:project, parent: root) |> member(admin, :admin)
      nested = insert(:project, parent: sandbox)

      conn =
        conn |> assign_bearer(admin) |> delete(~p"/api/projects/#{sandbox.id}")

      assert response(conn, 204) == ""
      assert scheduled?(sandbox)
      assert scheduled?(nested)
      refute scheduled?(root)
    end

    test "a root project admin deletes any sandbox in the workspace, without being a member of it",
         %{conn: conn} do
      root_admin = insert(:user)
      root = insert(:project) |> member(root_admin, :admin)
      sandbox = insert(:project, parent: root)
      deep = insert(:project, parent: sandbox)

      conn =
        conn |> assign_bearer(root_admin) |> delete(~p"/api/projects/#{deep.id}")

      assert response(conn, 204) == ""
      assert scheduled?(deep)
      refute scheduled?(sandbox)
    end

    test "an editor on the sandbox is refused 403", %{conn: conn} do
      editor = insert(:user)

      sandbox =
        insert(:project, parent: insert(:project)) |> member(editor, :editor)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(editor)
               |> delete(~p"/api/projects/#{sandbox.id}")
               |> json_response(403)

      refute scheduled?(sandbox)
    end

    test "role.none: a stranger gets 403 for a sandbox, a missing id and a malformed one",
         %{conn: conn} do
      stranger = insert(:user)
      sandbox = insert(:project, parent: insert(:project))

      for id <- [sandbox.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> assign_bearer(stranger)
                 |> delete("/api/projects/#{id}")
                 |> json_response(403)
      end
    end

    test "auth.mfa_missing: a sandbox owner without MFA on a project requiring it is 403",
         %{conn: conn} do
      owner = insert(:user)

      sandbox =
        insert(:project, parent: insert(:project), requires_mfa: true)
        |> member(owner, :owner)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(owner)
               |> delete(~p"/api/projects/#{sandbox.id}")
               |> json_response(403)
    end

    test "record.scheduled_for_deletion: deleting it again answers 409", %{
      conn: conn
    } do
      admin = insert(:user)

      sandbox =
        insert(:project,
          parent: insert(:project),
          scheduled_deletion: DateTime.utc_now()
        )
        |> member(admin, :admin)

      assert %{"code" => "scheduled_for_deletion"} =
               conn
               |> assign_bearer(admin)
               |> delete(~p"/api/projects/#{sandbox.id}")
               |> json_response(409)
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn} do
      sandbox = insert(:project, parent: insert(:project))
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> delete(~p"/api/projects/#{sandbox.id}")
               |> json_response(403)
    end
  end

  describe "SANDBOX-06 DELETE /api/projects/:id/scheduled_deletion on a sandbox" do
    setup do
      root = insert(:project)

      sandbox =
        insert(:project, parent: root, scheduled_deletion: DateTime.utc_now())

      nested =
        insert(:project, parent: sandbox, scheduled_deletion: DateTime.utc_now())

      %{root: root, sandbox: sandbox, nested: nested}
    end

    test "a sandbox admin restores it and its own sandboxes", %{
      conn: conn,
      sandbox: sandbox,
      nested: nested
    } do
      admin = insert(:user)
      member(sandbox, admin, :admin)

      assert %{"data" => %{"id" => id}} =
               conn
               |> assign_bearer(admin)
               |> delete(~p"/api/projects/#{sandbox.id}/scheduled_deletion")
               |> json_response(200)

      assert id == sandbox.id
      refute scheduled?(sandbox)
      refute scheduled?(nested)
    end

    test "a root project owner restores any sandbox in the workspace", %{
      conn: conn,
      root: root,
      sandbox: sandbox
    } do
      owner = insert(:user)
      member(root, owner, :owner)

      conn
      |> assign_bearer(owner)
      |> delete(~p"/api/projects/#{sandbox.id}/scheduled_deletion")
      |> json_response(200)

      refute scheduled?(sandbox)
    end

    test "a sandbox that isn't scheduled answers 404 to one who could restore it",
         %{conn: conn, root: root} do
      admin = insert(:user)
      live = insert(:project, parent: root) |> member(admin, :admin)

      assert %{"code" => "not_found"} =
               conn
               |> assign_bearer(admin)
               |> delete(~p"/api/projects/#{live.id}/scheduled_deletion")
               |> json_response(404)
    end

    test "an editor, a stranger and a missing id are refused 403", %{
      conn: conn,
      sandbox: sandbox
    } do
      editor = insert(:user)
      member(sandbox, editor, :editor)
      stranger = insert(:user)

      for {user, id} <- [
            {editor, sandbox.id},
            {stranger, sandbox.id},
            {stranger, Ecto.UUID.generate()}
          ] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> assign_bearer(user)
                 |> delete("/api/projects/#{id}/scheduled_deletion")
                 |> json_response(403)
      end

      assert scheduled?(sandbox)
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn, sandbox: sandbox} do
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> delete(~p"/api/projects/#{sandbox.id}/scheduled_deletion")
               |> json_response(403)
    end
  end
end
