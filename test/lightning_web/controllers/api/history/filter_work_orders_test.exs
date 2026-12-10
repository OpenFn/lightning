defmodule LightningWeb.API.History.FilterWorkOrdersTest do
  @moduledoc "HISTORY-01: a viewer can filter and search work orders."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp ids(conn),
    do: conn |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  describe "filtering and searching work orders" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    @tag role: :viewer
    test "a viewer narrows by last activity and sorts", %{
      conn: conn,
      project: project
    } do
      old =
        insert_work_order(project,
          inserted_at: ~U[2024-01-01 10:00:00.000000Z],
          last_activity: ~U[2024-01-01 10:00:00.000000Z]
        )

      new =
        insert_work_order(project,
          inserted_at: ~U[2024-02-01 10:00:00.000000Z],
          last_activity: ~U[2024-02-01 10:00:00.000000Z]
        )

      path = ~p"/api/projects/#{project}/work_orders"

      assert conn
             |> get(path, last_activity_after: "2024-01-15T00:00:00Z")
             |> ids() == [new.id]

      assert conn
             |> get(path, last_activity_before: "2024-01-15T00:00:00Z")
             |> ids() == [old.id]

      assert conn |> get(path, sort: "inserted_at") |> ids() == [old.id, new.id]
      assert conn |> get(path, sort: "-inserted_at") |> ids() == [new.id, old.id]
    end

    @tag role: :viewer
    test "a viewer searches by id and by input name", %{
      conn: conn,
      project: project
    } do
      named =
        insert_work_order(project,
          dataclip: build(:dataclip, project: project, name: "Patients batch")
        )

      other = insert_work_order(project)
      path = ~p"/api/projects/#{project}/work_orders"

      assert conn
             |> get(path, search: "patients", search_fields: "dataclip_name")
             |> ids() == [named.id]

      fragment = String.slice(other.id, 0, 8)

      assert conn |> get(path, search: fragment, search_fields: "id") |> ids() ==
               [other.id]
    end

    @tag role: :viewer
    test "the self link carries the filters, so the view can be shared", %{
      conn: conn,
      project: project
    } do
      insert_work_order(project, state: :failed)

      body =
        conn
        |> get(~p"/api/projects/#{project}/work_orders",
          state: "failed,crashed",
          search: "abc",
          search_fields: "id",
          sort: "-inserted_at"
        )
        |> json_response(200)

      self_link = URI.parse(body["links"]["self"])
      query = URI.decode_query(self_link.query)

      assert query["state"] == "failed,crashed"
      assert query["search"] == "abc"
      assert query["search_fields"] == "id"
      assert query["sort"] == "-inserted_at"

      # Following the shared link answers the same view.
      assert conn |> get(body["links"]["self"]) |> json_response(200) == body
    end

    test "bad search fields and sort are refused together", %{
      conn: conn,
      project: project
    } do
      conn
      |> get(~p"/api/projects/#{project}/work_orders",
        search_fields: "id,nope",
        sort: "sideways"
      )
      |> assert_problem(400, :invalid_parameter, [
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

  describe "channel requests alongside work orders" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    defp insert_request(project, attrs \\ []) do
      channel = insert(:channel, project: project)
      snapshot = insert(:channel_snapshot, channel: channel)

      request =
        insert(
          :channel_request,
          Keyword.merge([channel: channel, channel_snapshot: snapshot], attrs)
        )

      insert(:channel_event, channel_request: request)
      request
    end

    @tag role: :viewer
    test "a viewer lists the project's channel requests, newest first", %{
      conn: conn,
      project: project
    } do
      older = insert_request(project, started_at: ~U[2024-01-01 10:00:00Z])
      newer = insert_request(project, started_at: ~U[2024-01-02 10:00:00Z])
      insert_request(insert(:project))

      body =
        conn
        |> get(~p"/api/projects/#{project}/channel_requests")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [newer.id, older.id]

      assert %{
               "type" => "channel_requests",
               "attributes" => %{
                 "channel_id" => _,
                 "request_id" => _,
                 "state" => "pending",
                 "path" => "/api/v1/data",
                 "error_message" => nil
               }
             } = hd(body["data"])

      assert body["meta"]["total_entries"] == 2

      assert conn
             |> get(~p"/api/projects/#{project}/channel_requests",
               channel_id: older.channel_id
             )
             |> ids() == [older.id]
    end

    test "a channel_id that isn't a UUID is refused", %{
      conn: conn,
      project: project
    } do
      conn
      |> get(~p"/api/projects/#{project}/channel_requests", channel_id: "nope")
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "channel_id",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end

    test "a stranger is refused, whether or not the project exists", %{
      conn: conn,
      project: project
    } do
      stranger = assign_bearer(conn, insert(:user))

      for id <- [project.id, Ecto.UUID.generate()] do
        stranger
        |> get("/api/projects/#{id}/channel_requests")
        |> assert_problem(403, :forbidden)
      end
    end

    test "a project scheduled for deletion is refused", %{
      conn: conn,
      user: user
    } do
      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: user, role: :owner}]
        )

      conn
      |> get(~p"/api/projects/#{project}/channel_requests")
      |> assert_problem(409, :scheduled_for_deletion)
    end

    test "a member short of the project's MFA is refused", %{conn: conn} do
      user = insert(:user)

      project =
        insert(:project, requires_mfa: true, project_users: [%{user: user}])

      conn
      |> assign_bearer(user)
      |> get(~p"/api/projects/#{project}/channel_requests")
      |> assert_problem(403, :forbidden)
    end
  end
end
