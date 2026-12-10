defmodule LightningWeb.API.Sandboxes.PromotionRequestsTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    owner = insert(:user)
    editor = insert(:user)

    parent =
      insert(:project,
        project_users: [
          %{user_id: owner.id, role: :owner},
          %{user_id: editor.id, role: :editor}
        ]
      )

    insert(:simple_workflow, project: parent, name: "kept")
    insert(:simple_workflow, project: parent, name: "removed")

    {:ok, sandbox} = Projects.Sandboxes.provision(parent, owner, %{name: "dev"})

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(editor)

    %{conn: conn, owner: owner, editor: editor, parent: parent, sandbox: sandbox}
  end

  defp request_path(sandbox, id),
    do: ~p"/api/projects/#{sandbox.id}/promotion_requests/#{id}"

  defp sandbox_changes(sandbox, actor) do
    sandbox = Repo.preload(sandbox, :workflows)
    removed = Enum.find(sandbox.workflows, &(&1.name == "removed"))
    {:ok, _} = Lightning.Workflows.mark_for_deletion(removed, actor)
    insert(:simple_workflow, project: sandbox, name: "added")
  end

  defp names(project) do
    Repo.all(
      from w in Workflow,
        where: w.project_id == ^project.id and is_nil(w.deleted_at),
        select: w.name,
        order_by: w.name
    )
  end

  describe "SANDBOX-07 creating a promotion request" do
    test "an editor creates one listing what the sandbox changes against its parent",
         %{conn: conn, parent: parent, sandbox: sandbox, owner: owner} do
      sandbox_changes(sandbox, owner)
      id = Ecto.UUID.generate()

      body = conn |> put(request_path(sandbox, id), %{}) |> json_response(201)

      assert %{
               "data" => %{
                 "id" => ^id,
                 "type" => "promotion-requests",
                 "attributes" => %{"state" => "open", "changes" => changes}
               }
             } = body

      assert body["data"]["attributes"]["target_project_id"] == parent.id

      assert Enum.map(changes, &{&1["name"], &1["change"]}) == [
               {"added", "new"},
               {"removed", "deleted"}
             ]

      assert conn |> put(request_path(sandbox, id), %{}) |> json_response(200)
      assert conn |> get(request_path(sandbox, id)) |> json_response(200)
    end

    test "a viewer of the sandbox is refused 403", %{
      conn: conn,
      sandbox: sandbox
    } do
      viewer = insert(:user)
      insert(:project_user, project: sandbox, user: viewer, role: :viewer)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(viewer)
               |> put(request_path(sandbox, Ecto.UUID.generate()), %{})
               |> json_response(403)
    end

    test "a top-level project has no parent to promote into: 422", %{
      conn: conn,
      parent: parent
    } do
      assert %{
               "code" => "invalid",
               "errors" => [%{"path" => "project_id", "code" => "not_allowed"}]
             } =
               conn
               |> put(request_path(parent, Ecto.UUID.generate()), %{})
               |> json_response(422)
    end

    test "an id held by another sandbox's request is 409 id_taken", %{
      conn: conn,
      owner: owner,
      parent: parent,
      sandbox: sandbox
    } do
      {:ok, other} =
        Projects.Sandboxes.provision(parent, owner, %{name: "other"})

      id = Ecto.UUID.generate()
      {:ok, _} = Projects.PromotionRequests.create(other, owner, id)

      assert %{"code" => "id_taken"} =
               conn |> put(request_path(sandbox, id), %{}) |> json_response(409)
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn, sandbox: sandbox} do
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> put(request_path(sandbox, Ecto.UUID.generate()), %{})
               |> json_response(403)
    end
  end

  describe "SANDBOX-07 merging a promotion request" do
    test "merges the changes into the parent as a new version, removals included",
         %{conn: conn, editor: editor, parent: parent, sandbox: sandbox} do
      sandbox_changes(sandbox, editor)
      id = Ecto.UUID.generate()
      {:ok, _} = Projects.PromotionRequests.create(sandbox, editor, id)

      assert %{"data" => %{"attributes" => %{"state" => "merged"}}} =
               conn
               |> post(request_path(sandbox, id) <> "/merges", %{})
               |> json_response(201)

      assert names(parent) == ["added", "kept"]

      added = Repo.get_by!(Workflow, project_id: parent.id, name: "added")

      assert [%{kind: :promote, source_project_id: source_id}] =
               Repo.all(
                 from r in Lightning.Workflows.WorkflowRelease,
                   where: r.workflow_id == ^added.id
               )

      assert source_id == sandbox.id
      refute is_nil(Projects.get_project!(sandbox.id).id)

      assert %{
               "code" => "invalid",
               "errors" => [%{"path" => "id", "code" => "not_allowed"}]
             } =
               conn
               |> post(request_path(sandbox, id) <> "/merges", %{})
               |> json_response(422)
    end

    test "needs editor on the parent", %{
      conn: conn,
      owner: owner,
      sandbox: sandbox
    } do
      sandbox_only = insert(:user)
      insert(:project_user, project: sandbox, user: sandbox_only, role: :admin)
      id = Ecto.UUID.generate()
      {:ok, _} = Projects.PromotionRequests.create(sandbox, owner, id)

      assert %{"code" => "forbidden"} =
               conn
               |> assign_bearer(sandbox_only)
               |> post(request_path(sandbox, id) <> "/merges", %{})
               |> json_response(403)
    end

    test "a missing request is 404 to an editor on the parent", %{
      conn: conn,
      sandbox: sandbox
    } do
      assert %{"code" => "not_found"} =
               conn
               |> post(
                 request_path(sandbox, Ecto.UUID.generate()) <> "/merges",
                 %{}
               )
               |> json_response(404)
    end
  end
end
