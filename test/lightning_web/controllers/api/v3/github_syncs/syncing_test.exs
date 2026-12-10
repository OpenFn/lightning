defmodule LightningWeb.API.V3.GithubSyncs.SyncingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.GithubHelpers
  import Mox

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup :verify_on_exit!

  setup %{conn: conn} do
    editor = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user_id: editor.id, role: :editor},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    workflow = insert(:simple_workflow, project: project, name: "intake")

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     editor: editor,
     viewer: viewer,
     project: project,
     workflow: workflow}
  end

  defp sync(conn, project_id, workflow_id, attributes) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{project_id}/workflows/#{workflow_id}/github-syncs",
      Jason.encode!(%{
        "data" => %{"type" => "github-syncs", "attributes" => attributes}
      })
    )
  end

  defp expect_sync(repo_connection) do
    expect_create_installation_token(repo_connection.github_installation_id)
    expect_get_repo(repo_connection.repo)
    expect_create_workflow_dispatch(repo_connection.repo, "openfn-pull.yml")
  end

  describe "saving and pushing" do
    test "an editor saves the workflow's changes and the project is pushed to GitHub",
         %{conn: conn, editor: editor, project: project, workflow: workflow} do
      repo_connection = insert(:project_repo_connection, project: project)
      expect_sync(repo_connection)

      conn =
        conn
        |> with_pat(editor)
        |> sync(project.id, workflow.id, %{
          "commit_message" => "rename intake",
          "workflow" => %{"name" => "intake-renamed"}
        })

      assert %{
               "data" => %{
                 "type" => "workflows",
                 "id" => id,
                 "attributes" => %{"name" => "intake-renamed"}
               }
             } = json_response(conn, 202)

      assert id == workflow.id
      assert Repo.get!(Workflow, workflow.id).name == "intake-renamed"
    end

    test "without workflow changes, the saved workflow is pushed as it is",
         %{conn: conn, editor: editor, project: project, workflow: workflow} do
      repo_connection = insert(:project_repo_connection, project: project)
      expect_sync(repo_connection)

      conn =
        conn
        |> with_pat(editor)
        |> sync(project.id, workflow.id, %{"commit_message" => "sync"})

      assert %{"data" => %{"attributes" => %{"name" => "intake"}}} =
               json_response(conn, 202)
    end
  end

  describe "refusals" do
    test "a project with no repo connection is 409 not_connected, and nothing is saved",
         %{conn: conn, editor: editor, project: project, workflow: workflow} do
      conn =
        conn
        |> with_pat(editor)
        |> sync(project.id, workflow.id, %{
          "commit_message" => "x",
          "workflow" => %{"name" => "changed"}
        })

      assert_problem(conn, 409, :not_connected, [])
      assert Repo.get!(Workflow, workflow.id).name == "intake"
    end

    test "a missing commit message is 422", %{
      conn: conn,
      editor: editor,
      project: project,
      workflow: workflow
    } do
      insert(:project_repo_connection, project: project)

      conn = conn |> with_pat(editor) |> sync(project.id, workflow.id, %{})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/commit_message",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "invalid workflow changes are 422 under #/data/attributes/workflow, and nothing is pushed",
         %{conn: conn, editor: editor, project: project, workflow: workflow} do
      insert(:project_repo_connection, project: project)

      conn =
        conn
        |> with_pat(editor)
        |> sync(project.id, workflow.id, %{
          "commit_message" => "x",
          "workflow" => %{"name" => ""}
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/workflow/name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "GitHub refusing the sync is 502 github_refused; the save stands",
         %{conn: conn, editor: editor, project: project, workflow: workflow} do
      repo_connection = insert(:project_repo_connection, project: project)
      expect_create_installation_token(repo_connection.github_installation_id)
      expect_get_repo(repo_connection.repo, 404, %{"message" => "Not Found"})

      conn =
        conn
        |> with_pat(editor)
        |> sync(project.id, workflow.id, %{
          "commit_message" => "x",
          "workflow" => %{"name" => "saved-anyway"}
        })

      assert_problem(conn, 502, :github_refused, [])
      assert Repo.get!(Workflow, workflow.id).name == "saved-anyway"
    end
  end

  describe "who may reach it" do
    test "a viewer and a non-member get 403 for an existing, unknown or malformed id",
         %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
      insert(:project_repo_connection, project: project)

      for caller <- [viewer, insert(:user)],
          id <- [workflow.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> sync(project.id, id, %{"commit_message" => "x"})
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
