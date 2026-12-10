defmodule LightningWeb.API.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    user = insert(:user)
    parent = insert(:project, project_users: [%{user_id: user.id, role: :owner}])

    {:ok, sandbox} =
      Projects.Sandboxes.provision(parent, user, %{name: "staging"})

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(user)

    %{conn: conn, user: user, parent: parent, sandbox: sandbox}
  end

  defp member(project, user, role) do
    insert(:project_user, project: project, user: user, role: role)
    project
  end

  defp preview_path(parent, sandbox),
    do: ~p"/api/projects/#{parent.id}/sandboxes/#{sandbox.id}/merge_previews"

  defp merge_path(parent, sandbox),
    do: ~p"/api/projects/#{parent.id}/sandboxes/#{sandbox.id}/merges"

  describe "SANDBOX-04 previewing a merge" do
    test "lists new workflows, sandbox-only credentials and collections, and warns of a diverged target",
         %{conn: conn, user: user, parent: parent} do
      kept = insert(:simple_workflow, project: parent, name: "kept")

      {:ok, sandbox} =
        Projects.Sandboxes.provision(parent, user, %{name: "with-kept"})

      insert(:simple_workflow, project: sandbox, name: "fresh")
      credential = insert(:credential, user: user, name: "Acme")
      insert(:project_credential, project: sandbox, credential: credential)
      insert(:collection, project: sandbox, name: "cases")

      # Each side records its own version, so the target's head is one the
      # sandbox never had: the target changed after the sandbox was made.
      sandbox_kept =
        Enum.find(
          Repo.preload(sandbox, :workflows).workflows,
          &(&1.name == "kept")
        )

      {:ok, _} =
        Lightning.WorkflowVersions.record_version(
          sandbox_kept,
          "aaa111111111",
          "app"
        )

      {:ok, _} =
        Lightning.WorkflowVersions.record_version(kept, "bbb222222222", "app")

      body =
        conn |> post(preview_path(parent, sandbox), %{}) |> json_response(200)

      assert body["target_project_id"] == parent.id

      assert [
               %{"name" => "fresh", "change" => "new", "diverged" => false},
               %{
                 "name" => "kept",
                 "target_workflow_id" => kept_id,
                 "diverged" => true
               }
             ] = body["workflows"]

      assert kept_id == kept.id

      assert [%{"code" => "diverged", "workflow" => "kept"}] = body["warnings"]

      assert [%{"credential_id" => credential_id, "name" => "Acme"}] =
               body["credentials"]

      assert credential_id == credential.id
      assert body["collections"] == ["cases"]
    end

    test "a target that is the sandbox itself is 422 at #/target_project_id",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      assert %{
               "code" => "invalid",
               "errors" => [
                 %{"pointer" => "#/target_project_id", "code" => "not_allowed"}
               ]
             } =
               conn
               |> post(preview_path(parent, sandbox), %{
                 target_project_id: sandbox.id
               })
               |> json_response(422)
    end

    test "a target where the caller isn't an editor is 422 not_found", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      other = insert(:project)

      assert %{
               "code" => "invalid",
               "errors" => [
                 %{"pointer" => "#/target_project_id", "code" => "not_found"}
               ]
             } =
               conn
               |> post(preview_path(parent, sandbox), %{
                 target_project_id: other.id
               })
               |> json_response(422)
    end
  end

  describe "SANDBOX-04 merging" do
    test "copies the chosen workflows into the parent and schedules the sandbox for deletion",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      chosen = insert(:simple_workflow, project: sandbox, name: "chosen")
      _left = insert(:simple_workflow, project: sandbox, name: "left-behind")

      body =
        conn
        |> post(merge_path(parent, sandbox), %{workflow_ids: [chosen.id]})
        |> json_response(201)

      assert %{
               "data" => %{"id" => parent_id},
               "meta" => %{"sandbox_deletion" => "scheduled", "warnings" => []}
             } = body

      assert parent_id == parent.id

      names =
        parent
        |> Repo.preload(:workflows, force: true)
        |> Map.fetch!(:workflows)
        |> Enum.map(& &1.name)

      assert "chosen" in names
      refute "left-behind" in names
      refute is_nil(Projects.get_project!(sandbox.id).scheduled_deletion)
    end

    test "creates the chosen collections empty, and skips the others", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      insert(:collection, project: sandbox, name: "wanted")
      insert(:collection, project: sandbox, name: "unwanted")

      conn
      |> post(merge_path(parent, sandbox), %{collections: ["wanted"]})
      |> json_response(201)

      names =
        parent
        |> Repo.preload(:collections, force: true)
        |> Map.fetch!(:collections)
        |> Enum.map(& &1.name)

      assert names == ["wanted"]
    end

    test "ids that aren't the sandbox's are 422 not_found entries", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      assert %{
               "code" => "invalid",
               "errors" => [
                 %{"pointer" => "#/workflow_ids/0", "code" => "not_found"}
               ]
             } =
               conn
               |> post(merge_path(parent, sandbox), %{
                 workflow_ids: [Ecto.UUID.generate()]
               })
               |> json_response(422)

      assert is_nil(Projects.get_project!(sandbox.id).scheduled_deletion)
    end

    test "needs editor on the target: a viewer on the parent who admins the sandbox is refused",
         %{conn: conn, parent: parent} do
      admin = insert(:user)
      member(parent, admin, :viewer)
      sandbox = insert(:project, parent: parent) |> member(admin, :admin)

      assert %{
               "code" => "invalid",
               "errors" => [
                 %{"pointer" => "#/target_project_id", "code" => "not_found"}
               ]
             } =
               conn
               |> assign_bearer(admin)
               |> post(merge_path(parent, sandbox), %{})
               |> json_response(422)
    end

    test "an editor on the sandbox may not merge it", %{
      conn: conn,
      parent: parent,
      sandbox: sandbox
    } do
      editor = insert(:user)
      member(parent, editor, :editor)
      member(sandbox, editor, :editor)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(editor)
               |> post(merge_path(parent, sandbox), %{})
               |> json_response(403)
    end

    test "a sandbox of another project is 404 to a member of the path's project",
         %{conn: conn, parent: parent} do
      other_sandbox = insert(:project, parent: insert(:project))

      assert %{"code" => "not_found"} =
               conn
               |> post(merge_path(parent, other_sandbox), %{})
               |> json_response(404)
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> post(merge_path(parent, sandbox), %{})
               |> json_response(403)
    end
  end
end
