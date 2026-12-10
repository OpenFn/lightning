defmodule LightningWeb.API.Sandboxes.EditingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(project, user, role) do
    insert(:project_user, project: project, user: user, role: role)
    project
  end

  describe "SANDBOX-03 PUT /api/projects/:id on a sandbox" do
    test "a sandbox admin renames it and changes its colour", %{conn: conn} do
      admin = insert(:user)

      sandbox =
        insert(:project, parent: insert(:project), name: "old")
        |> member(admin, :admin)

      assert %{"data" => %{"attributes" => %{"name" => "renamed"}}} =
               conn
               |> assign_bearer(admin)
               |> put(~p"/api/projects/#{sandbox.id}", %{
                 name: "renamed",
                 description: "trying things",
                 color: "#336699"
               })
               |> json_response(200)

      sandbox = Projects.get_project!(sandbox.id)

      assert {sandbox.name, sandbox.description, sandbox.color} ==
               {"renamed", "trying things", "#336699"}
    end

    test "a root project admin edits a sandbox they aren't a member of", %{
      conn: conn
    } do
      root_admin = insert(:user)
      root = insert(:project) |> member(root_admin, :admin)

      sandbox =
        insert(:project, parent: insert(:project, parent: root), name: "deep")

      conn
      |> assign_bearer(root_admin)
      |> put(~p"/api/projects/#{sandbox.id}", %{name: "renamed"})
      |> json_response(200)

      assert Projects.get_project!(sandbox.id).name == "renamed"
    end

    test "a name a sibling has is 422 with a taken entry", %{conn: conn} do
      admin = insert(:user)
      parent = insert(:project)
      insert(:project, parent: parent, name: "taken")

      sandbox =
        insert(:project, parent: parent, name: "mine") |> member(admin, :admin)

      assert %{
               "code" => "invalid",
               "errors" => [%{"pointer" => "#/name", "code" => "taken"}]
             } =
               conn
               |> assign_bearer(admin)
               |> put(~p"/api/projects/#{sandbox.id}", %{name: "taken"})
               |> json_response(422)
    end

    test "an editor on the sandbox, and an admin of a parent that isn't the root, are refused",
         %{conn: conn} do
      editor = insert(:user)
      middle_admin = insert(:user)

      middle =
        insert(:project, parent: insert(:project))
        |> member(middle_admin, :admin)

      sandbox =
        insert(:project, parent: middle, name: "keep") |> member(editor, :editor)

      for user <- [editor, middle_admin] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> assign_bearer(user)
                 |> put(~p"/api/projects/#{sandbox.id}", %{name: "renamed"})
                 |> json_response(403)
      end

      assert Projects.get_project!(sandbox.id).name == "keep"
    end

    test "auth.mfa_missing: a sandbox admin who hasn't set up MFA is refused", %{
      conn: conn
    } do
      admin = insert(:user)

      sandbox =
        insert(:project, parent: insert(:project), requires_mfa: true)
        |> member(admin, :admin)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(admin)
               |> put(~p"/api/projects/#{sandbox.id}", %{name: "renamed"})
               |> json_response(403)
    end
  end
end
