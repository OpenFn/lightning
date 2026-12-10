defmodule LightningWeb.API.Channels.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  setup do
    {project, users} = project_with_members()
    %{project: project, users: users}
  end

  describe "reading channels" do
    test "a viewer lists the project's channels by name, with the project's totals",
         %{conn: conn, project: project, users: users} do
      b = insert(:channel, project: project, name: "b-channel")
      a = insert(:channel, project: project, name: "a-channel")
      insert(:channel, name: "elsewhere")
      channel_request(b)
      channel_request(b)

      conn =
        conn |> as(users.viewer) |> get("/api/projects/#{project.id}/channels")

      body = json_response(conn, 200)

      assert Enum.map(body["data"], & &1["id"]) == [a.id, b.id]

      assert Enum.map(body["data"], & &1["attributes"]["request_count"]) == [
               0,
               2
             ]

      assert body["meta"] == %{
               "total_entries" => 2,
               "total_pages" => 1,
               "page_number" => 1,
               "page_size" => 10,
               "total_channels" => 2,
               "total_requests" => 2
             }
    end

    test "pages with page and page_size", %{
      conn: conn,
      project: project,
      users: users
    } do
      for n <- 1..3, do: insert(:channel, project: project, name: "c#{n}")

      conn =
        conn
        |> as(users.viewer)
        |> get("/api/projects/#{project.id}/channels?page=2&page_size=2")

      body = json_response(conn, 200)
      assert [%{"attributes" => %{"name" => "c3"}}] = body["data"]
      assert body["meta"]["total_channels"] == 3
      assert body["links"]["prev"] =~ "page=1"
      assert body["links"]["next"] == nil
    end

    test "a viewer reads one channel with its auth ids and last activity", %{
      conn: conn,
      project: project,
      users: users
    } do
      %{channel: channel, wam: wam, credential: credential} =
        full_channel(project)

      request = channel_request(channel)

      conn =
        conn
        |> as(users.viewer)
        |> get("/api/projects/#{project.id}/channels/#{channel.id}")

      attrs = json_response(conn, 200)["data"]["attributes"]
      assert attrs["client_auth_method_ids"] == [wam.id]
      assert attrs["destination_credential_id"] == credential.id
      assert attrs["request_count"] == 1

      {:ok, last, _} = DateTime.from_iso8601(attrs["last_activity"])
      assert DateTime.compare(last, request.started_at) == :eq
    end
  end

  describe "reading the request log" do
    test "a viewer lists requests newest first, with the destination's response or error",
         %{conn: conn, project: project, users: users} do
      channel = insert(:channel, project: project)

      ok =
        channel_request(channel,
          state: :success,
          started_at: ~U[2026-01-01 00:00:00.000000Z]
        )

      insert(:channel_event, channel_request: ok, request_path: "/ok")

      failed =
        channel_request(channel,
          state: :error,
          started_at: ~U[2026-01-02 00:00:00.000000Z]
        )

      insert(:channel_error_event,
        channel_request: failed,
        request_path: "/bad",
        error_message: "econnrefused"
      )

      conn =
        conn
        |> as(users.viewer)
        |> get("/api/projects/#{project.id}/channel_requests")

      body = json_response(conn, 200)

      assert Enum.map(body["data"], fn %{"id" => id, "attributes" => attrs} ->
               {id, attrs["state"], attrs["path"], attrs["error_message"]}
             end) == [
               {failed.id, "error", "/bad", "econnrefused"},
               {ok.id, "success", "/ok", nil}
             ]

      assert body["meta"]["total_entries"] == 2
    end

    test "filters by channel_id, and refuses one that isn't a UUID", %{
      project: project,
      users: users
    } do
      one = insert(:channel, project: project)
      two = insert(:channel, project: project)
      r1 = channel_request(one)
      channel_request(two)

      filtered =
        build_conn()
        |> as(users.viewer)
        |> get(
          "/api/projects/#{project.id}/channel_requests?channel_id=#{one.id}"
        )

      assert Enum.map(json_response(filtered, 200)["data"], & &1["id"]) == [
               r1.id
             ]

      bad =
        build_conn()
        |> as(users.viewer)
        |> get("/api/projects/#{project.id}/channel_requests?channel_id=nope")

      assert_problem(bad, 400, :invalid_parameter, [
        %{
          "parameter" => "channel_id",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end

    test "a viewer reads one request with its response and detail", %{
      conn: conn,
      project: project,
      users: users
    } do
      %{channel: channel, wam: wam, credential: credential} =
        full_channel(project)

      project_credential =
        Lightning.Repo.get_by!(Lightning.Projects.ProjectCredential,
          credential_id: credential.id
        )

      request =
        channel_request(channel,
          state: :success,
          client_auth_type: "api",
          client_webhook_auth_method: wam,
          destination_credential: project_credential
        )

      insert(:channel_event,
        channel_request: request,
        request_query_string: "a=1"
      )

      conn =
        conn |> as(users.viewer) |> get("/api/channel_requests/#{request.id}")

      attrs = json_response(conn, 200)["data"]["attributes"]

      assert attrs["client_auth"] == %{
               "type" => "api",
               "method_id" => wam.id,
               "method_name" => wam.name
             }

      assert attrs["destination_credential"] == %{
               "id" => project_credential.id,
               "name" => credential.name
             }

      assert attrs["channel_snapshot"] == %{
               "name" => channel.name,
               "destination_url" => channel.destination_url,
               "lock_version" => channel.lock_version
             }

      assert attrs["request"]["query_string"] == "a=1"

      assert attrs["request"]["headers"] == [
               ["content-type", "application/json"],
               ["authorization", "[REDACTED]"]
             ]

      assert attrs["response"] == %{
               "status" => 200,
               "headers" => [["content-type", "application/json"]],
               "body" => ~s({"status":"ok"}),
               "body_size" => 15
             }

      assert attrs["timing"]["latency_us"] == 350_000
      assert attrs["error_category"] == nil
      assert attrs["wiped"] == false
    end
  end

  describe "who may read" do
    test "non-members and the service account are refused alike, whatever the id",
         %{conn: conn, project: project} do
      channel = insert(:channel, project: project)
      request = channel_request(channel)
      outsider = insert(:user)

      {sa_conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(
          put_req_header(conn, "accept", "application/json"),
          ["projects:write"]
        )

      for caller <- [as(build_conn(), outsider), sa_conn] do
        for path <- [
              "/api/projects/#{project.id}/channels",
              "/api/projects/#{project.id}/channel_requests"
            ] do
          assert_problem(get(caller, path), 403, :forbidden, [])
        end

        for id <- [channel.id, Ecto.UUID.generate(), "not-a-uuid"] do
          assert_problem(
            get(caller, "/api/projects/#{project.id}/channels/#{id}"),
            403,
            :forbidden,
            []
          )
        end

        for id <- [request.id, Ecto.UUID.generate(), "not-a-uuid"] do
          assert_problem(
            get(caller, "/api/channel_requests/#{id}"),
            403,
            :forbidden,
            []
          )
        end
      end
    end

    test "a member who hasn't set up MFA the project requires is refused",
         %{conn: conn} do
      viewer = insert(:user, mfa_enabled: false)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [build(:project_user, user: viewer, role: :viewer)]
        )

      conn = conn |> as(viewer) |> get("/api/projects/#{project.id}/channels")

      assert_problem(conn, 403, :forbidden, [])
    end

    test "a member hears 404 for a channel that isn't in the project", %{
      conn: conn,
      project: project,
      users: users
    } do
      elsewhere = insert(:channel)

      conn =
        conn
        |> as(users.viewer)
        |> get("/api/projects/#{project.id}/channels/#{elsewhere.id}")

      assert_problem(conn, 404, :not_found, [])
    end
  end
end
