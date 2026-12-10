defmodule LightningWeb.API.V3.Merges.MergingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Collections.Collection
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    owner = insert(:user)

    parent =
      insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     parent: parent,
     sandbox: sandbox}
  end

  defp merge(conn, sandbox_id, attributes, meta \\ nil) do
    body = %{"data" => %{"type" => "merges", "attributes" => attributes}}
    body = if meta, do: Map.put(body, "meta", meta), else: body

    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v3/projects/#{sandbox_id}/merges", Jason.encode!(body))
  end

  defp workflow_names(project_id) do
    Repo.all(
      from w in Workflow,
        where: w.project_id == ^project_id and is_nil(w.deleted_at),
        select: w.name,
        order_by: w.name
    )
  end

  describe "merging" do
    test "brings the chosen workflows and collections across, and schedules the sandbox for deletion",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      chosen = insert(:simple_workflow, project: sandbox, name: "chosen")
      insert(:simple_workflow, project: sandbox, name: "left-behind")
      insert(:collection, project: sandbox, name: "chosen-collection")
      insert(:collection, project: sandbox, name: "skipped-collection")

      conn =
        conn
        |> with_pat(owner)
        |> merge(sandbox.id, %{
          "target_id" => parent.id,
          "workflow_ids" => [chosen.id],
          "collection_names" => ["chosen-collection"]
        })

      assert %{"data" => %{"type" => "projects", "id" => id}} =
               json_response(conn, 200)

      assert id == parent.id
      assert workflow_names(parent.id) == ["chosen"]

      assert Repo.get_by(Collection,
               project_id: parent.id,
               name: "chosen-collection"
             )

      refute Repo.get_by(Collection,
               project_id: parent.id,
               name: "skipped-collection"
             )

      assert Repo.get!(Project, sandbox.id).scheduled_deletion
    end

    test "a target changed since the sandbox was made is refused until confirmed",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      target_wf = insert(:simple_workflow, project: parent, name: "shared")
      sandbox_wf = insert(:simple_workflow, project: sandbox, name: "shared")

      {:ok, _} =
        Lightning.WorkflowVersions.record_version(
          target_wf,
          "aaa111111111",
          "app"
        )

      {:ok, _} =
        Lightning.WorkflowVersions.record_version(
          sandbox_wf,
          "bbb222222222",
          "app"
        )

      refused =
        conn |> with_pat(owner) |> merge(sandbox.id, %{"target_id" => parent.id})

      assert_problem(refused, 409, :target_diverged, [
        %{
          "pointer" => "#/meta/confirm_diverged",
          "code" => "diverged",
          "detail" => ~s(workflow "shared" changed in the target)
        }
      ])

      refute Repo.get!(Project, sandbox.id).scheduled_deletion

      confirmed =
        conn
        |> with_pat(owner)
        |> merge(sandbox.id, %{"target_id" => parent.id}, %{
          "confirm_diverged" => true
        })

      assert json_response(confirmed, 200)
      assert Repo.get!(Project, sandbox.id).scheduled_deletion
    end
  end

  describe "a sandbox's own name and description" do
    test "an edit to them stays with the sandbox; a merge does not carry it to the target",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      conn
      |> with_pat(owner)
      |> put_v3_project(sandbox.id, %{
        "name" => "renamed-sandbox",
        "description" => "only the sandbox's"
      })
      |> json_response(200)

      conn
      |> with_pat(owner)
      |> merge(sandbox.id, %{"target_id" => parent.id})
      |> json_response(200)

      parent_after = Repo.get!(Project, parent.id)

      assert {parent_after.name, parent_after.description} ==
               {parent.name, parent.description}

      assert Repo.get!(Project, sandbox.id).name == "renamed-sandbox"
    end
  end

  describe "refusals" do
    test "a target the caller isn't an editor on, outside the workspace, or the sandbox itself, is a 422 at target_id",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      viewer_target = insert(:project, parent: parent)
      insert(:project_user, project: viewer_target, user: owner, role: :viewer)

      elsewhere =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      for target_id <- [
            viewer_target.id,
            elsewhere.id,
            sandbox.id,
            Ecto.UUID.generate()
          ] do
        conn =
          conn
          |> with_pat(owner)
          |> merge(sandbox.id, %{"target_id" => target_id})

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/data/attributes/target_id",
            "code" => "not_found",
            "detail" => "names nothing you can see"
          }
        ])
      end

      refute Repo.get!(Project, sandbox.id).scheduled_deletion
    end

    test "a body without target_id is 422", %{
      conn: conn,
      owner: owner,
      sandbox: sandbox
    } do
      conn = conn |> with_pat(owner) |> merge(sandbox.id, %{})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/target_id",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "who may reach it" do
    test "an editor or viewer of the sandbox, a non-member, and the service account get 403",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      editor = insert(:user)
      viewer = insert(:user)
      outsider = insert(:user)
      insert(:project_user, project: sandbox, user: editor, role: :editor)
      insert(:project_user, project: sandbox, user: viewer, role: :viewer)
      {sa_conn, _account} = with_service_account(conn, ["projects:write"])

      callers =
        Enum.map([editor, viewer, outsider], &with_pat(conn, &1)) ++ [sa_conn]

      for caller <- callers,
          id <- [sandbox.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = merge(caller, id, %{"target_id" => parent.id})
        assert_problem(conn, 403, :forbidden, [])
      end
    end

    test "a project in main is not a sandbox: 409 not_a_sandbox", %{
      conn: conn,
      owner: owner,
      parent: parent
    } do
      other =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      conn =
        conn |> with_pat(owner) |> merge(parent.id, %{"target_id" => other.id})

      assert_problem(conn, 409, :not_a_sandbox, [])
    end
  end
end
