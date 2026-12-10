defmodule LightningWeb.API.V3.Workflows.SaveAndSyncTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Mox

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup :verify_on_exit!

  setup %{conn: conn} do
    editor = insert(:user)
    project = insert(:project, project_users: [%{user: editor, role: :editor}])
    workflow = insert(:simple_workflow, project: project, name: "before")

    {:ok,
     conn:
       conn |> put_req_header("accept", "application/json") |> with_pat(editor),
     project: project,
     workflow: workflow}
  end

  defp sync(conn, workflow, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{workflow.project_id}/workflows/#{workflow.id}/sync",
      Jason.encode!(body)
    )
  end

  defp body(attributes, meta),
    do: %{
      "data" => %{"type" => "workflows", "attributes" => attributes},
      "meta" => meta
    }

  describe "saving and pushing to GitHub" do
    test "an editor saves the workflow and the project is pushed with the commit message",
         %{conn: conn, project: project, workflow: workflow} do
      repo_connection = insert(:project_repo_connection, project: project)

      expect_create_installation_token(repo_connection.github_installation_id)
      expect_get_repo(repo_connection.repo)
      expect_create_workflow_dispatch(repo_connection.repo, "openfn-pull.yml")

      conn =
        sync(
          conn,
          workflow,
          body(%{"name" => "after"}, %{"commit_message" => "rename it"})
        )

      body = json_response(conn, 200)
      assert body["data"]["id"] == workflow.id
      assert body["data"]["attributes"]["name"] == "after"
      assert Repo.get!(Workflow, workflow.id).name == "after"
    end

    test "a project with no GitHub connection is 409 and nothing is saved",
         %{conn: conn, workflow: workflow} do
      conn =
        sync(
          conn,
          workflow,
          body(%{"name" => "after"}, %{"commit_message" => "m"})
        )

      assert_problem(conn, 409, :not_connected, [])
      assert Repo.get!(Workflow, workflow.id).name == "before"
    end

    test "a commit message is required", %{
      conn: conn,
      project: project,
      workflow: workflow
    } do
      insert(:project_repo_connection, project: project)

      conn = sync(conn, workflow, body(%{"name" => "after"}, %{}))

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/meta/commit_message",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert Repo.get!(Workflow, workflow.id).name == "before"
    end

    test "a viewer may not save and push", %{workflow: workflow} do
      viewer = insert(:user)

      insert(:project_user,
        project_id: workflow.project_id,
        user: viewer,
        role: :viewer
      )

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(viewer)
        |> sync(workflow, body(%{}, %{"commit_message" => "m"}))

      assert_problem(conn, 403, :forbidden, [])
    end
  end
end
