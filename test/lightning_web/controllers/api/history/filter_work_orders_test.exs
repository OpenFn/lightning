defmodule LightningWeb.API.History.FilterWorkOrdersTest do
  @moduledoc "HISTORY-01: Viewer can filter and search work orders."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
    conn = put_req_header(conn, "accept", "application/json")

    {:ok, conn: assign_bearer(conn, viewer), project: project, viewer: viewer}
  end

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  describe "searching work orders" do
    test "finds a work order by part of its id", %{conn: conn, project: project} do
      wanted = insert_work_order(project)
      insert_work_order(project)
      part = String.slice(wanted.id, 0, 8)

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?search=#{part}&search_fields=id"
             )
             |> ids() == [wanted.id]
    end

    test "finds a work order by its input's name", %{
      conn: conn,
      project: project
    } do
      wanted =
        insert_work_order(project,
          dataclip: build(:dataclip, project: project, name: "patients-batch")
        )

      insert_work_order(project)

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?search=patients&search_fields=dataclip_name"
             )
             |> ids() == [wanted.id]
    end

    test "an unknown search field or sort is 400 invalid_parameter", %{
      conn: conn,
      project: project
    } do
      conn
      |> get(
        ~p"/api/projects/#{project.id}/work_orders?search_fields=nope&sort=name"
      )
      |> assert_problem(400, :invalid_parameter)
      |> then(fn body ->
        assert body["errors"] |> Enum.map(& &1["parameter"]) |> Enum.sort() ==
                 ["search_fields", "sort"]
      end)
    end
  end

  describe "filtering and sorting" do
    test "filters on last activity and sorts by inserted_at", %{
      conn: conn,
      project: project
    } do
      old =
        insert_work_order(project,
          inserted_at: ~U[2024-01-01 10:00:00.000000Z],
          last_activity: ~U[2024-01-01 10:00:00.000000Z]
        )

      a =
        insert_work_order(project,
          inserted_at: ~U[2024-02-01 10:00:00.000000Z],
          last_activity: ~U[2024-03-05 10:00:00.000000Z]
        )

      b =
        insert_work_order(project,
          inserted_at: ~U[2024-02-02 10:00:00.000000Z],
          last_activity: ~U[2024-03-01 10:00:00.000000Z]
        )

      path = ~p"/api/projects/#{project.id}/work_orders"

      assert conn
             |> get(path <> "?last_activity_after=2024-02-01T00:00:00Z")
             |> ids() == [a.id, b.id]

      assert conn
             |> get(
               path <>
                 "?last_activity_after=2024-02-01T00:00:00Z&sort=-inserted_at"
             )
             |> ids() == [b.id, a.id]

      assert conn
             |> get(path <> "?last_activity_before=2024-02-01T00:00:00Z")
             |> ids() == [old.id]
    end
  end

  describe "sharing the filtered view as a link" do
    test "the page links carry every filter applied", %{
      conn: conn,
      project: project
    } do
      insert_work_order(project, state: :failed)

      links =
        conn
        |> get(
          ~p"/api/projects/#{project.id}/work_orders?state=failed&search=abc&sort=-inserted_at&ignored=1"
        )
        |> json_response(200)
        |> Map.fetch!("links")

      query =
        links["self"] |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

      assert query == %{
               "page" => "1",
               "page_size" => "10",
               "search" => "abc",
               "sort" => "-inserted_at",
               "state" => "failed"
             }

      # Following the link gives the same view back.
      assert conn |> get(links["self"]) |> json_response(200)
    end
  end

  describe "channel requests alongside work orders" do
    setup %{project: project} do
      channel = insert(:channel, project: project)
      snapshot = insert(:channel_snapshot, channel: channel)
      {:ok, channel: channel, snapshot: snapshot}
    end

    test "a viewer lists the project's channel requests, newest first", %{
      conn: conn,
      project: project,
      channel: channel,
      snapshot: snapshot
    } do
      older =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          state: :failed,
          started_at: ~U[2024-01-01 10:00:00.000000Z]
        )

      insert(:channel_event,
        channel_request: older,
        type: :error,
        request_path: "/trackedEntityInstances",
        error_message: "econnrefused"
      )

      newer =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          state: :success,
          started_at: ~U[2024-01-02 10:00:00.000000Z]
        )

      other_channel = insert(:channel)

      insert(:channel_request,
        channel: other_channel,
        channel_snapshot: insert(:channel_snapshot, channel: other_channel)
      )

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/channel_requests")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [newer.id, older.id]

      assert %{
               "type" => "channel_requests",
               "attributes" => %{
                 "channel_id" => channel_id,
                 "state" => "failed",
                 "path" => "/trackedEntityInstances",
                 "error_message" => "econnrefused"
               }
             } = List.last(body["data"])

      assert channel_id == channel.id
      assert body["meta"]["total_entries"] == 2
    end

    test "filters by channel, and refuses a channel_id that isn't a UUID", %{
      conn: conn,
      project: project,
      channel: channel,
      snapshot: snapshot
    } do
      wanted =
        insert(:channel_request, channel: channel, channel_snapshot: snapshot)

      other = insert(:channel, project: project)

      insert(:channel_request,
        channel: other,
        channel_snapshot: insert(:channel_snapshot, channel: other)
      )

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}"
             )
             |> ids() == [wanted.id]

      conn
      |> get(~p"/api/projects/#{project.id}/channel_requests?channel_id=nope")
      |> assert_problem(400, :invalid_parameter)
    end

    test "a stranger, and the service account, are 403", %{
      conn: conn,
      project: project
    } do
      conn
      |> assign_bearer(insert(:user))
      |> get(~p"/api/projects/#{project.id}/channel_requests")
      |> assert_problem(403, :forbidden)

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account
      |> get(~p"/api/projects/#{project.id}/channel_requests")
      |> assert_problem(403, :forbidden)
    end

    # The story map says "not found"; the spec's order of checks
    # (errors.md, step 4) answers 409 scheduled_for_deletion. The spec wins.
    test "a project scheduled for deletion is 409 to its members", %{
      conn: conn,
      viewer: viewer
    } do
      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: viewer, role: :viewer}]
        )

      conn
      |> get(~p"/api/projects/#{project.id}/channel_requests")
      |> assert_problem(409, :scheduled_for_deletion)
    end
  end
end
