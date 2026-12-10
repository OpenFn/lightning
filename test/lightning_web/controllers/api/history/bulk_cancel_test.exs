defmodule LightningWeb.API.History.BulkCancelTest do
  @moduledoc "HISTORY-05: Editor can cancel many work orders at once."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Repo

  setup %{conn: conn} do
    editor = insert(:user)
    project = insert(:project, project_users: [%{user: editor, role: :editor}])
    workflow = insert(:workflow, project: project)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(editor)

    {:ok, conn: conn, project: project, workflow: workflow}
  end

  defp path(project),
    do: ~p"/api/projects/#{project.id}/work_orders/cancellations"

  test "only runs not yet started are cancelled", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    waiting = insert_run(workflow, state: :available)
    started = insert_run(workflow, state: :started)
    claimed = insert_run(workflow, state: :claimed)

    assert conn
           |> post(path(project), %{
             work_order_ids: [
               waiting.work_order_id,
               started.work_order_id,
               claimed.work_order_id
             ]
           })
           |> json_response(202) == %{"cancelled" => 1}

    assert Repo.reload!(waiting).state == :cancelled
    assert Repo.reload!(started).state == :started
    assert Repo.reload!(claimed).state == :claimed
  end

  test "cancels what a filter matches, every one, beyond 100 runs", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    runs = for _ <- 1..105, do: insert_run(workflow, state: :available)
    other = insert_run(insert(:project), state: :available)

    assert conn
           |> post(path(project), %{filter: %{}})
           |> json_response(202) == %{"cancelled" => 105}

    assert Enum.all?(runs, &(Repo.reload!(&1).state == :cancelled))
    assert Repo.reload!(other).state == :available
  end

  test "refuses a body with both selections", %{conn: conn, project: project} do
    conn
    |> post(path(project), %{filter: %{}, work_order_ids: []})
    |> assert_problem(422, :invalid)
  end

  test "a viewer and the service account are 403", %{
    conn: conn,
    project: project
  } do
    viewer = insert(:user)
    insert(:project_user, project: project, user: viewer, role: :viewer)

    conn
    |> assign_bearer(viewer)
    |> post(path(project), %{work_order_ids: []})
    |> assert_problem(403, :forbidden)

    {service_account, _account} = with_service_account(conn, ["projects:write"])

    service_account
    |> post(path(project), %{work_order_ids: []})
    |> assert_problem(403, :forbidden)
  end
end
