defmodule LightningWeb.API.Sandboxes.ManagingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    user = insert(:user)
    token = Lightning.Accounts.generate_api_token(user)

    %{
      user: user,
      conn: put_req_header(conn, "authorization", "Bearer " <> token)
    }
  end

  defp tree(user, root_role, sandbox_role) do
    root =
      insert(:project,
        name: "root",
        project_users:
          if(root_role, do: [%{user: user, role: root_role}], else: [])
      )

    sandbox =
      insert(:project,
        name: "staging",
        parent: root,
        project_users:
          if(sandbox_role, do: [%{user: user, role: sandbox_role}], else: [])
      )

    {root, sandbox}
  end

  describe "editing a sandbox's details" do
    test "a sandbox admin renames it and changes its colour", %{
      conn: conn,
      user: user
    } do
      {_root, sandbox} = tree(user, nil, :admin)

      conn =
        put(conn, ~p"/api/projects/#{sandbox}", %{
          "name" => "renamed",
          "color" => "#112233"
        })

      assert %{"data" => %{"attributes" => %{"name" => "renamed"}}} =
               json_response(conn, 200)

      assert %{name: "renamed", color: "#112233"} =
               Projects.get_project!(sandbox.id)
    end

    test "a root admin who isn't a member of the sandbox may edit it", %{
      conn: conn,
      user: user
    } do
      {_root, sandbox} = tree(user, :admin, nil)

      conn = put(conn, ~p"/api/projects/#{sandbox}", %{"name" => "from-root"})

      assert json_response(conn, 200)["data"]["attributes"]["name"] ==
               "from-root"
    end

    test "a sibling's name is 422 taken", %{conn: conn, user: user} do
      {root, sandbox} = tree(user, nil, :owner)
      insert(:project, parent: root, name: "taken")

      conn
      |> put(~p"/api/projects/#{sandbox}", %{"name" => "taken"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])
    end

    test "an editor on the sandbox, and a root editor, are refused", %{
      conn: conn,
      user: user
    } do
      for {root_role, sandbox_role} <- [{nil, :editor}, {:editor, :editor}] do
        {_root, sandbox} = tree(user, root_role, sandbox_role)

        conn
        |> put(~p"/api/projects/#{sandbox}", %{"name" => "nope"})
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "deleting a sandbox" do
    test "a sandbox admin schedules it and its own sandboxes for deletion", %{
      conn: conn,
      user: user
    } do
      {_root, sandbox} = tree(user, nil, :admin)
      child = insert(:project, parent: sandbox)

      conn = delete(conn, ~p"/api/projects/#{sandbox}")

      assert response(conn, 204) == ""
      assert Projects.get_project!(sandbox.id).scheduled_deletion
      assert Projects.get_project!(child.id).scheduled_deletion
    end

    test "a root owner or admin may delete any sandbox in the workspace", %{
      conn: conn,
      user: user
    } do
      for root_role <- [:owner, :admin] do
        {_root, sandbox} = tree(user, root_role, nil)
        deeper = insert(:project, parent: sandbox)

        conn |> delete(~p"/api/projects/#{deeper}") |> response(204)
        assert Projects.get_project!(deeper.id).scheduled_deletion
      end
    end

    test "deleting one already scheduled is 409", %{conn: conn, user: user} do
      {_root, sandbox} = tree(user, nil, :admin)

      Repo.update!(
        Ecto.Changeset.change(sandbox,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )
      )

      conn
      |> delete(~p"/api/projects/#{sandbox}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "an editor, a viewer and a non-member get 403 for any id", %{
      conn: conn,
      user: user
    } do
      for role <- [:editor, :viewer, nil] do
        {_root, sandbox} = tree(user, nil, role)

        for id <- [sandbox.id, Ecto.UUID.generate(), "nope"] do
          conn
          |> delete("/api/projects/#{id}")
          |> assert_problem(403, :forbidden, [])
        end
      end
    end

    test "a root project still needs its owner", %{conn: conn, user: user} do
      {root, _sandbox} = tree(user, :admin, nil)

      conn
      |> delete(~p"/api/projects/#{root}")
      |> assert_problem(403, :forbidden, [])

      owned = insert(:project, project_users: [%{user: user, role: :owner}])
      conn |> delete(~p"/api/projects/#{owned}") |> response(204)
    end
  end

  describe "restoring a sandbox" do
    setup %{user: user} do
      {root, sandbox} = tree(user, nil, :admin)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      sandbox =
        Repo.update!(Ecto.Changeset.change(sandbox, scheduled_deletion: now))

      %{root: root, sandbox: sandbox}
    end

    test "a sandbox admin restores it", %{conn: conn, sandbox: sandbox} do
      conn = delete(conn, ~p"/api/projects/#{sandbox}/scheduled_deletion")

      assert json_response(conn, 200)["data"]["id"] == sandbox.id
      assert is_nil(Projects.get_project!(sandbox.id).scheduled_deletion)
    end

    test "one that isn't scheduled is 404", %{conn: conn, user: user} do
      {_root, live} = tree(user, nil, :admin)

      conn
      |> delete(~p"/api/projects/#{live}/scheduled_deletion")
      |> assert_problem(404, :not_found, [])
    end

    test "an editor is refused", %{conn: conn, user: user} do
      {_root, sandbox} = tree(user, nil, :editor)

      Repo.update!(
        Ecto.Changeset.change(sandbox,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )
      )

      conn
      |> delete(~p"/api/projects/#{sandbox}/scheduled_deletion")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
