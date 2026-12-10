defmodule LightningWeb.ExperimentChecks.History.History01Test do
  @moduledoc """
  HISTORY-01: Viewer can filter and search work orders.

  Frozen black-box checks, written from the API spec only.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_work_order: 2]
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  defp api(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(api(conn), user), user}
  end

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  defp path_of(url) do
    %URI{path: path, query: query} = URI.parse(url)
    if query, do: "#{path}?#{query}", else: path
  end

  setup %{conn: conn} do
    project = insert(:project)
    workflow = insert(:workflow, project: project)
    other_workflow = insert(:workflow, project: project)

    failed_a = insert_work_order(workflow, state: :failed)
    failed_b = insert_work_order(workflow, state: :failed)
    _success = insert_work_order(workflow, state: :success)
    failed_elsewhere = insert_work_order(other_workflow, state: :failed)

    {viewer, _user} = member(conn, project, :viewer)

    %{
      conn: conn,
      project: project,
      workflow: workflow,
      viewer: viewer,
      failed_a: failed_a,
      failed_b: failed_b,
      failed_elsewhere: failed_elsewhere
    }
  end

  @tag story: "HISTORY-01", story_line: "story"
  test "HISTORY-01 story a viewer can filter and search the project's work orders",
       %{viewer: viewer, project: project, workflow: workflow} = ctx do
    filtered =
      get(
        viewer,
        "/api/projects/#{project.id}/work_orders?state=failed&workflow_id=#{workflow.id}"
      )

    assert MapSet.new(ids(filtered)) ==
             MapSet.new([ctx.failed_a.id, ctx.failed_b.id])

    for entry <- json_response(filtered, 200)["data"] do
      assert entry["type"] == "work_orders"
      assert entry["attributes"]["state"] == "failed"
    end

    # Search by part of a work order's id (planned additional scope: search).
    fragment = String.slice(ctx.failed_a.id, 0, 13)

    searched =
      get(
        viewer,
        "/api/projects/#{project.id}/work_orders?state=failed&search=#{fragment}&search_fields=id"
      )

    assert ids(searched) == [ctx.failed_a.id]
  end

  @tag story: "HISTORY-01", story_line: "req:1"
  test "HISTORY-01 req:1 the filtered view can be shared as a link",
       %{viewer: viewer, project: project, workflow: workflow} = ctx do
    first =
      get(
        viewer,
        "/api/projects/#{project.id}/work_orders?state=failed&workflow_id=#{workflow.id}&page_size=1"
      )

    body = json_response(first, 200)
    self_link = body["links"]["self"]
    assert is_binary(self_link)
    assert self_link =~ "state=failed"
    assert self_link =~ "workflow_id=#{workflow.id}"

    # Following the shared link (by another viewer) gives the same view.
    {other_viewer, _} = member(ctx.conn, project, :viewer)
    again = get(other_viewer, path_of(self_link))
    assert ids(again) == Enum.map(body["data"], & &1["id"])

    # The next page link keeps the filters too.
    next_link = body["links"]["next"]
    assert is_binary(next_link)
    assert next_link =~ "state=failed"

    all =
      ids(again) ++ ids(get(other_viewer, path_of(next_link)))

    assert MapSet.new(all) == MapSet.new([ctx.failed_a.id, ctx.failed_b.id])
  end

  @tag story: "HISTORY-01", story_line: "req:2"
  test "HISTORY-01 req:2 channel requests are listed alongside work orders",
       %{viewer: viewer, project: project} do
    channel = insert(:channel, project: project)
    {:ok, snapshot} = Lightning.Channels.get_or_create_current_snapshot(channel)

    request =
      insert(:channel_request,
        channel: channel,
        channel_snapshot: snapshot,
        state: :success
      )

    other_channel = insert(:channel, project: insert(:project))

    {:ok, other_snapshot} =
      Lightning.Channels.get_or_create_current_snapshot(other_channel)

    _other =
      insert(:channel_request,
        channel: other_channel,
        channel_snapshot: other_snapshot,
        state: :success
      )

    conn = get(viewer, "/api/projects/#{project.id}/channel_requests")
    body = json_response(conn, 200)

    assert [entry] = body["data"]
    assert entry["id"] == request.id
    assert entry["type"] == "channel_requests"
    assert entry["attributes"]["channel_id"] == channel.id
    assert entry["attributes"]["state"] == "success"

    # And work orders are listed for the same viewer and project.
    assert get(viewer, "/api/projects/#{project.id}/work_orders")
           |> json_response(200)
  end

  @tag story: "HISTORY-01", story_line: "cross:role.none"
  test "HISTORY-01 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project} do
    stranger = assign_bearer(api(conn), insert(:user))

    stranger
    |> get("/api/projects/#{project.id}/work_orders?state=failed")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-01", story_line: "cross:auth.mfa_missing"
  test "HISTORY-01 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    insert_work_order(guarded, state: :failed)
    {viewer, _} = member(conn, guarded, :viewer)

    viewer
    |> get("/api/projects/#{guarded.id}/work_orders?state=failed")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-01", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-01 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    insert_work_order(doomed, state: :failed)
    {viewer, _} = member(conn, doomed, :viewer)

    viewer
    |> get("/api/projects/#{doomed.id}/work_orders?state=failed")
    |> assert_problem(409, :scheduled_for_deletion)
  end

  @tag story: "HISTORY-01", story_line: "cross:auth.missing_grant"
  test "HISTORY-01 cross:auth.missing_grant a token without projects:write is refused",
       %{conn: conn, project: project} do
    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    [
      get(token_conn, "/api/projects/#{project.id}/work_orders?state=failed"),
      get(token_conn, "/api/work_orders?project_id=#{project.id}&state=failed")
    ]
    |> assert_refused_for_scope("projects:write")
  end
end
