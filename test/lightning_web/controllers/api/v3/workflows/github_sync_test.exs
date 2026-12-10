defmodule LightningWeb.API.V3.Workflows.GithubSyncTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.GithubHelpers
  import Mox

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup :verify_on_exit!

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp sync(conn, project_id, workflow_id, attributes),
    do:
      post(
        conn,
        ~p"/api/v3/projects/#{project_id}/workflows/#{workflow_id}/github_syncs",
        Jason.encode!(%{
          "data" => %{"type" => "github-syncs", "attributes" => attributes}
        })
      )

  setup do
    editor = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    workflow = insert(:simple_workflow, project: project, name: "outbound")
    %{editor: editor, viewer: viewer, project: project, workflow: workflow}
  end

  test "an editor saves changes and pushes the project to its repo", %{
    conn: conn,
    editor: editor,
    project: project,
    workflow: workflow
  } do
    repo_connection = insert(:project_repo_connection, project: project)
    expect_create_installation_token(repo_connection.github_installation_id)
    expect_get_repo(repo_connection.repo)
    expect_create_workflow_dispatch(repo_connection.repo, "openfn-pull.yml")

    response =
      conn
      |> as(editor)
      |> sync(project.id, workflow.id, %{
        "commit_message" => "rename outbound",
        "workflow" => %{"name" => "outbound-v2"}
      })
      |> json_response(202)

    assert %{"data" => %{"id" => id, "attributes" => %{"name" => "outbound-v2"}}} =
             response

    assert id == workflow.id
    assert Repo.get(Workflow, workflow.id).name == "outbound-v2"
  end

  test "GitHub refusing the sync is 502, with the changes already saved", %{
    conn: conn,
    editor: editor,
    project: project,
    workflow: workflow
  } do
    repo_connection = insert(:project_repo_connection, project: project)
    expect_create_installation_token(repo_connection.github_installation_id)
    expect_get_repo(repo_connection.repo, 404, %{})

    conn
    |> as(editor)
    |> sync(project.id, workflow.id, %{"commit_message" => "push"})
    |> assert_problem(502, :github_sync_failed, [])
  end

  test "a project with no repo connection is 409 not_connected", %{
    conn: conn,
    editor: editor,
    project: project,
    workflow: workflow
  } do
    conn
    |> as(editor)
    |> sync(project.id, workflow.id, %{"commit_message" => "push"})
    |> assert_problem(409, :not_connected, [])
  end

  test "a commit message is required", %{
    conn: conn,
    editor: editor,
    project: project,
    workflow: workflow
  } do
    insert(:project_repo_connection, project: project)

    conn
    |> as(editor)
    |> sync(project.id, workflow.id, %{})
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/data/attributes/commit_message",
        "code" => "required",
        "detail" => "can't be blank"
      }
    ])
  end

  test "a viewer and a non-member get 403 for an existing, unknown or malformed id",
       %{conn: conn, viewer: viewer, project: project, workflow: workflow} do
    for user <- [viewer, insert(:user)],
        id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
      conn
      |> as(user)
      |> sync(project.id, id, %{"commit_message" => "push"})
      |> assert_problem(403, :forbidden, [])
    end
  end
end
