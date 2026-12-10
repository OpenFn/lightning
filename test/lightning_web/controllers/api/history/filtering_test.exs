defmodule LightningWeb.API.History.FilteringTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  import Lightning.TestUtils, only: [flush_log_search_index: 0]

  alias Lightning.Channels

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  describe "filtering and searching work orders" do
    @tag role: :viewer
    test "last_activity bounds and sort narrow and order the list", %{
      conn: conn,
      project: project
    } do
      old =
        insert_work_order(project,
          last_activity: ~U[2024-01-01 00:00:00.000000Z],
          inserted_at: ~U[2024-01-01 00:00:00.000000Z]
        )

      mid =
        insert_work_order(project,
          last_activity: ~U[2024-02-01 00:00:00.000000Z],
          inserted_at: ~U[2024-01-02 00:00:00.000000Z]
        )

      new =
        insert_work_order(project,
          last_activity: ~U[2024-03-01 00:00:00.000000Z],
          inserted_at: ~U[2024-01-03 00:00:00.000000Z]
        )

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?last_activity_after=2024-01-15T00:00:00Z&last_activity_before=2024-03-15T00:00:00Z&sort=inserted_at"
             )
             |> ids() == [mid.id, new.id]

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?sort=-last_activity"
             )
             |> ids() == [new.id, mid.id, old.id]
    end

    test "search finds work orders by part of their id or their input's name",
         %{conn: conn, project: project} do
      named =
        insert_work_order(project,
          dataclip: build(:dataclip, project: project, name: "patients-batch-7")
        )

      _other = insert_work_order(project)
      part = String.slice(named.id, 0, 8)

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?search=batch-7&search_fields=dataclip_name"
             )
             |> ids() == [named.id]

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/work_orders?search=#{part}&search_fields=id"
             )
             |> ids() == [named.id]
    end

    test "search finds work orders by words in their log", %{
      conn: conn,
      project: project
    } do
      run = insert_run(project)
      insert(:log_line, run: run, message: "Upserted tracked entity abc")
      flush_log_search_index()
      _other = insert_work_order(project)

      assert conn
             |> get(~p"/api/projects/#{project.id}/work_orders?search=tracked")
             |> ids() == [run.work_order_id]
    end

    test "the filtered view comes back as a link that shows it again", %{
      conn: conn,
      project: project
    } do
      insert_work_order(project, state: :failed)

      %{"links" => %{"self" => self}} =
        conn
        |> get(
          ~p"/api/projects/#{project.id}/work_orders?state=failed&search=x&search_fields=id,log&sort=-inserted_at&last_activity_after=2024-01-01T00:00:00Z&unknown=1"
        )
        |> json_response(200)

      uri = URI.parse(self)

      assert uri.path == "/api/projects/#{project.id}/work_orders"

      assert URI.decode_query(uri.query) == %{
               "state" => "failed",
               "search" => "x",
               "search_fields" => "id,log",
               "sort" => "-inserted_at",
               "last_activity_after" => "2024-01-01T00:00:00.000000Z",
               "page" => "1",
               "page_size" => "10"
             }
    end

    test "every bad new filter is reported together", %{
      conn: conn,
      project: project
    } do
      conn
      |> get(
        ~p"/api/projects/#{project.id}/work_orders?sort=name&search_fields=title&last_activity_after=yesterday"
      )
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "last_activity_after",
          "code" => "type",
          "detail" => "is invalid"
        },
        %{
          "parameter" => "search_fields",
          "code" => "not_allowed",
          "detail" => "has an invalid entry"
        },
        %{
          "parameter" => "sort",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }
      ])
    end
  end

  describe "listing channel requests" do
    @tag role: :viewer
    test "a viewer lists them beside work orders, newest first, and by channel",
         %{conn: conn, project: project} do
      channel = insert(:channel, project: project)
      other_channel = insert(:channel, project: project)
      {:ok, snapshot} = Channels.get_or_create_current_snapshot(channel)

      {:ok, other_snapshot} =
        Channels.get_or_create_current_snapshot(other_channel)

      older =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          state: :success,
          started_at: ~U[2024-01-01 00:00:00.000000Z],
          completed_at: ~U[2024-01-01 00:00:01.000000Z]
        )

      insert(:channel_event, channel_request: older, request_path: "/patients")

      newer =
        insert(:channel_request,
          channel: other_channel,
          channel_snapshot: other_snapshot,
          state: :error,
          started_at: ~U[2024-01-02 00:00:00.000000Z]
        )

      insert(:channel_error_event,
        channel_request: newer,
        request_path: "/x",
        error_message: "nxdomain"
      )

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/channel_requests")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [newer.id, older.id]

      assert List.last(body["data"]) == %{
               "type" => "channel_requests",
               "id" => older.id,
               "attributes" => %{
                 "channel_id" => channel.id,
                 "request_id" => older.request_id,
                 "state" => "success",
                 "path" => "/patients",
                 "error_message" => nil,
                 "started_at" => "2024-01-01T00:00:00.000000Z",
                 "completed_at" => "2024-01-01T00:00:01.000000Z"
               },
               "relationships" => %{},
               "links" => %{}
             }

      assert body["meta"] == %{
               "total_entries" => 2,
               "total_pages" => 1,
               "page_number" => 1,
               "page_size" => 10
             }

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}"
             )
             |> ids() == [older.id]
    end

    test "who may reach it", %{conn: member, project: project} do
      stranger = assign_bearer(member, insert(:user))
      {service_account, _} = with_service_account(member, ["projects:write"])
      unknown = Ecto.UUID.generate()

      for {caller, path, status, code, entries} <- [
            {stranger, "/api/projects/#{project.id}/channel_requests", 403,
             :forbidden, []},
            {stranger, "/api/projects/#{unknown}/channel_requests", 403,
             :forbidden, []},
            {member, "/api/projects/#{unknown}/channel_requests", 403,
             :forbidden, []},
            {member,
             "/api/projects/#{project.id}/channel_requests?channel_id=nope", 400,
             :invalid_parameter,
             [not_a_uuid_entry(%{"parameter" => "channel_id"})]},
            {service_account, "/api/projects/#{unknown}/channel_requests", 404,
             :not_found, []}
          ] do
        caller |> get(path) |> assert_problem(status, code, entries)
      end
    end
  end
end
