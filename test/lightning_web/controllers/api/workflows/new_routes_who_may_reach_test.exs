defmodule LightningWeb.API.Workflows.NewRoutesWhoMayReachTest do
  @moduledoc """
  Who may reach the routes added for deleting, copying, exporting, past
  versions and webhook auth methods: a caller who isn't a member hears the same
  403 whether or not the record exists, and a project scheduled for deletion
  answers 409.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  setup :assign_bearer_for_api

  defp requests(project_id, id) do
    [
      {:delete, "/api/projects/#{project_id}/workflows/#{id}"},
      {:post, "/api/projects/#{project_id}/workflows/#{id}/copies"},
      {:get, "/api/projects/#{project_id}/workflows/#{id}/yaml"},
      {:get, "/api/workflows/#{id}/snapshots"},
      {:get, "/api/projects/#{project_id}/webhook_auth_methods"},
      {:put, "/api/projects/#{project_id}/webhook_auth_methods/#{id}"},
      {:put, "/api/projects/#{project_id}/triggers/#{id}/webhook_auth_methods"}
    ]
  end

  test "a caller who isn't a member is refused alike, whatever the id", %{
    conn: conn
  } do
    project = insert(:project)
    workflow = insert(:simple_workflow, project: project)

    for id <- [workflow.id, Ecto.UUID.generate(), "not-a-uuid"],
        {method, path} <- requests(project.id, id) do
      conn = dispatch(conn, @endpoint, method, path, Jason.encode!(%{}))
      assert_problem(conn, 403, :forbidden, [])
    end
  end

  test "a project scheduled for deletion answers 409", %{conn: conn, user: user} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: user, role: :owner}]
      )

    workflow = insert(:simple_workflow, project: project)

    for {method, path} <- requests(project.id, workflow.id),
        not String.starts_with?(path, "/api/workflows/") do
      conn = dispatch(conn, @endpoint, method, path, Jason.encode!(%{}))
      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
