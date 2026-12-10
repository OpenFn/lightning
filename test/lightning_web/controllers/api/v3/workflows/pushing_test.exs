defmodule LightningWeb.API.V3.Workflows.PushingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.GithubHelpers
  import Mox

  setup :verify_on_exit!

  setup %{conn: conn} do
    Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _, _ ->
      :ok
    end)

    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp project_with(role) do
    user = insert(:user)
    project = insert(:project, project_users: [%{user: user, role: role}])
    {user, project}
  end

  test "an editor pushes a saved workflow's project to its repo", %{conn: conn} do
    {editor, project} = project_with(:editor)
    workflow = insert(:simple_workflow, project: project)
    connection = insert(:project_repo_connection, project: project)

    expect_create_installation_token(connection.github_installation_id)
    expect_get_repo(connection.repo)
    expect_create_workflow_dispatch(connection.repo, "openfn-pull.yml")

    conn =
      conn
      |> with_pat(editor)
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/api/v3/projects/#{project}/workflows/#{workflow}/push",
        Jason.encode!(%{"meta" => %{"commit_message" => "ship it"}})
      )

    assert response(conn, 202) == ""
  end

  test "a project with no repo connection answers 409 not_connected", %{
    conn: conn
  } do
    {editor, project} = project_with(:editor)
    workflow = insert(:simple_workflow, project: project)

    conn =
      conn
      |> with_pat(editor)
      |> post(~p"/api/v3/projects/#{project}/workflows/#{workflow}/push")

    assert_problem(conn, 409, :not_connected, [])
  end

  test "a viewer is refused for an existing, unknown or malformed id", %{
    conn: conn
  } do
    {viewer, project} = project_with(:viewer)
    workflow = insert(:simple_workflow, project: project)

    for id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
      conn =
        conn
        |> with_pat(viewer)
        |> post(~p"/api/v3/projects/#{project}/workflows/#{id}/push")

      assert_problem(conn, 403, :forbidden, [])
    end
  end
end
