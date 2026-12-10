defmodule LightningWeb.API.V3.Workflows.PushingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.GithubHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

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

    workflow = insert(:simple_workflow, project: project, name: "intake")
    %{editor: editor, viewer: viewer, project: project, workflow: workflow}
  end

  defp push_workflow(user, project, workflow, document) do
    build_conn()
    |> assign_bearer(user)
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/push",
      Jason.encode!(document)
    )
  end

  defp document(attributes, meta),
    do: %{data: %{type: "workflows", attributes: attributes}, meta: meta}

  test "an editor saves a workflow and pushes it to GitHub",
       %{editor: editor, project: project, workflow: workflow} do
    connection = insert(:project_repo_connection, project: project)

    expect_create_installation_token(connection.github_installation_id)
    expect_get_repo(connection.repo)
    expect_create_workflow_dispatch(connection.repo, "openfn-pull.yml")

    assert %{
             "data" => %{"id" => id, "attributes" => %{"name" => "renamed"}},
             "meta" => %{"github_sync" => "started"}
           } =
             editor
             |> push_workflow(
               project,
               workflow,
               document(%{name: "renamed"}, %{commit_message: "rename"})
             )
             |> json_response(200)

    assert id == workflow.id
    assert Repo.get!(Workflow, workflow.id).name == "renamed"
  end

  test "the workflow is saved even when GitHub refuses the sync",
       %{editor: editor, project: project, workflow: workflow} do
    connection = insert(:project_repo_connection, project: project)

    expect_create_installation_token(connection.github_installation_id)
    expect_get_repo(connection.repo, 404, %{"message" => "Not Found"})

    assert %{"meta" => %{"github_sync" => "failed"}} =
             editor
             |> push_workflow(
               project,
               workflow,
               document(%{name: "renamed"}, %{commit_message: "rename"})
             )
             |> json_response(200)

    assert Repo.get!(Workflow, workflow.id).name == "renamed"
  end

  test "a project not connected to GitHub is refused before anything is saved",
       %{editor: editor, project: project, workflow: workflow} do
    editor
    |> push_workflow(
      project,
      workflow,
      document(%{name: "renamed"}, %{commit_message: "rename"})
    )
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/data",
        "code" => "not_supported",
        "detail" => "the project is not connected to GitHub"
      }
    ])

    assert Repo.get!(Workflow, workflow.id).name == "intake"
  end

  test "a commit message is required", %{
    editor: editor,
    project: project,
    workflow: workflow
  } do
    insert(:project_repo_connection, project: project)

    editor
    |> push_workflow(project, workflow, document(%{}, %{commit_message: " "}))
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/meta/commit_message",
        "code" => "required",
        "detail" => "can't be blank"
      }
    ])
  end

  test "an invalid change points at the attribute", %{
    editor: editor,
    project: project,
    workflow: workflow
  } do
    insert(:project_repo_connection, project: project)

    body =
      editor
      |> push_workflow(
        project,
        workflow,
        document(%{name: ""}, %{commit_message: "x"})
      )
      |> assert_problem(422, :invalid)

    assert Enum.any?(
             body["errors"],
             &(&1["pointer"] == "#/data/attributes/name")
           )
  end

  test "a viewer is refused", %{
    viewer: viewer,
    project: project,
    workflow: workflow
  } do
    viewer
    |> push_workflow(project, workflow, document(%{}, %{commit_message: "x"}))
    |> assert_problem(403, :forbidden)
  end

  test "a non-collaborator is refused", %{project: project, workflow: workflow} do
    insert(:user)
    |> push_workflow(project, workflow, document(%{}, %{commit_message: "x"}))
    |> assert_problem(403, :forbidden)
  end

  test "a token without projects:write is refused", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    {conn, _} = with_service_account(conn, ["credentials:write"])

    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/push",
      "{}"
    )
    |> assert_problem(403, :insufficient_scope)
  end
end
