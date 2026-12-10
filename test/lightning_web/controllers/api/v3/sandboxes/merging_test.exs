defmodule LightningWeb.API.V3.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.GithubHelpers
  import Mox

  setup :verify_on_exit!

  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    owner = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        project_users: [%{user: owner, role: :owner}]
      )

    workflow = insert(:simple_workflow, project: parent, name: "Alpha")

    {:ok, _} =
      Workflows.save_workflow(Workflows.change_workflow(workflow, %{}), owner)

    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    {:ok,
     conn:
       conn |> put_req_header("accept", "application/json") |> with_pat(owner),
     owner: owner,
     parent: parent,
     sandbox: sandbox}
  end

  defp merge(conn, sandbox, attributes, meta \\ %{}) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{sandbox.id}/merge",
      Jason.encode!(%{
        "data" => %{"type" => "sandbox-merges", "attributes" => attributes},
        "meta" => meta
      })
    )
  end

  defp rename_workflow(project, from, to, actor) do
    workflow = Repo.get_by!(Workflow, project_id: project.id, name: from)

    {:ok, _} =
      workflow
      |> Repo.preload([:jobs, :triggers, :edges])
      |> Workflows.change_workflow(%{name: to})
      |> Workflows.save_workflow(actor)
  end

  describe "merging a sandbox" do
    test "an admin merges it into the parent, and the sandbox is scheduled for deletion",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      sandbox_workflow = Repo.get_by!(Workflow, project_id: sandbox.id)

      change_body(sandbox_workflow, "fn(s => 3)", owner)

      conn = merge(conn, sandbox, %{"target_project_id" => parent.id})

      body = json_response(conn, 200)
      assert body["data"]["id"] == parent.id

      assert job_bodies(parent, "Alpha") == ["fn(s => 3)"]

      assert %DateTime{} = Repo.reload!(sandbox).scheduled_deletion
    end

    test "a target that changed since the sandbox was made is refused, unless accepted",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      parent_workflow = Repo.get_by!(Workflow, project_id: parent.id)

      change_body(parent_workflow, "fn(s => 5)", owner)

      refused = merge(conn, sandbox, %{"target_project_id" => parent.id})

      assert_problem(refused, 409, :target_diverged, [
        %{
          "pointer" => "#/data/attributes/target_project_id",
          "code" => "diverged",
          "detail" =>
            ~s(workflow "Alpha" changed in the target since the sandbox was made)
        }
      ])

      assert Repo.reload!(sandbox).scheduled_deletion == nil

      accepted =
        merge(conn, sandbox, %{"target_project_id" => parent.id}, %{
          "accept_divergence" => true
        })

      assert json_response(accepted, 200)["data"]["id"] == parent.id
    end

    test "only the chosen workflows are brought across",
         %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
      other = insert(:simple_workflow, project: sandbox, name: "Beta")

      {:ok, _} =
        Workflows.save_workflow(Workflows.change_workflow(other, %{}), owner)

      rename_workflow(sandbox, "Alpha", "Alpha", owner)

      conn =
        merge(conn, sandbox, %{
          "target_project_id" => parent.id,
          "workflow_ids" => [other.id]
        })

      assert json_response(conn, 200)
      assert Repo.get_by(Workflow, project_id: parent.id, name: "Beta")
    end
  end

  describe "a sandbox's own name and description" do
    test "an edit to the sandbox stays with it; a merge does not carry it to the target",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      edited =
        put_v3_project(conn, sandbox.id, %{
          "name" => "renamed-sandbox",
          "description" => "only here"
        })

      assert json_response(edited, 200)["data"]["attributes"]["name"] ==
               "renamed-sandbox"

      merged = merge(conn, sandbox, %{"target_project_id" => parent.id})
      assert json_response(merged, 200)

      parent = Repo.reload!(parent)
      assert parent.name == "parent"
      assert parent.description == nil
      assert Repo.reload!(sandbox).name == "renamed-sandbox"
    end
  end

  describe "merging into a GitHub-connected target" do
    test "the target is pushed to its repo before and after the merge",
         %{conn: conn, parent: parent, sandbox: sandbox} do
      repo_connection = insert(:project_repo_connection, project: parent)

      for _push <- 1..2 do
        expect_create_installation_token(repo_connection.github_installation_id)
        expect_get_repo(repo_connection.repo)
        expect_create_workflow_dispatch(repo_connection.repo, "openfn-pull.yml")
      end

      conn = merge(conn, sandbox, %{"target_project_id" => parent.id})

      assert json_response(conn, 200)["data"]["id"] == parent.id
    end
  end

  describe "refusals" do
    test "a target outside the workspace, or unknown, is a 422 entry", %{
      conn: conn,
      sandbox: sandbox
    } do
      elsewhere = insert(:project)

      for target <- [elsewhere.id, Ecto.UUID.generate(), "nope"] do
        conn = merge(conn, sandbox, %{"target_project_id" => target})

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/data/attributes/target_project_id",
            "code" => "not_found",
            "detail" => "names nothing you can see"
          }
        ])
      end
    end

    test "a target where the caller is only a viewer is a no_access entry",
         %{sandbox: sandbox, parent: parent} do
      admin = insert(:user)
      insert(:project_user, project: sandbox, user: admin, role: :admin)
      insert(:project_user, project: parent, user: admin, role: :viewer)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(admin)
        |> merge(sandbox, %{"target_project_id" => parent.id})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/target_project_id",
          "code" => "no_access",
          "detail" => "you need editor or above on it"
        }
      ])
    end

    test "an editor of the sandbox may not merge it", %{
      sandbox: sandbox,
      parent: parent
    } do
      editor = insert(:user)
      insert(:project_user, project: sandbox, user: editor, role: :editor)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(editor)
        |> merge(sandbox, %{"target_project_id" => parent.id})

      assert_problem(conn, 403, :forbidden, [])
    end

    test "a project that isn't a sandbox is 409", %{conn: conn, parent: parent} do
      conn = merge(conn, parent, %{"target_project_id" => parent.id})
      assert_problem(conn, 409, :not_a_sandbox, [])
      assert Repo.reload!(parent) |> Map.get(:scheduled_deletion) == nil
      assert %Project{} = Repo.reload!(parent)
    end
  end

  defp change_body(workflow, body, actor) do
    workflow = Repo.preload(workflow, [:jobs, :triggers, :edges])

    {:ok, _} =
      workflow
      |> Workflows.change_workflow(%{
        jobs: Enum.map(workflow.jobs, &%{id: &1.id, body: body})
      })
      |> Workflows.save_workflow(actor)
  end

  defp job_bodies(project, name) do
    Workflow
    |> Repo.get_by!(project_id: project.id, name: name)
    |> Repo.preload(:jobs)
    |> Map.fetch!(:jobs)
    |> Enum.map(& &1.body)
  end
end
