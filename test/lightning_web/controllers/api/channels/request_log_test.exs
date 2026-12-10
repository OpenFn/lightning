defmodule LightningWeb.API.Channels.RequestLogTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.ChannelsHelpers
  import Lightning.Factories

  setup %{conn: conn}, do: member_conn(conn, :viewer)

  describe "reading the request log" do
    test "a viewer lists the project's requests newest first, with the destination's outcome",
         %{conn: conn, project: project} do
      channel = insert(:channel, project: project)
      other = insert(:channel, project: project)

      old =
        log_request(channel,
          state: :success,
          started_at: ~U[2026-01-01 00:00:00.000000Z]
        )

      insert(:channel_event, channel_request: old, request_path: "/ok")

      new =
        log_request(other,
          state: :failed,
          started_at: ~U[2026-01-02 00:00:00.000000Z]
        )

      insert(:channel_event,
        channel_request: new,
        type: :error,
        request_path: "/broken",
        response_status: nil,
        response_headers: nil,
        error_message: "econnrefused"
      )

      log_request(insert(:channel, project: insert(:project)))

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/channel_requests")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [new.id, old.id]

      [newest, oldest] = body["data"]

      assert newest["type"] == "channel_requests"

      assert newest["attributes"] == %{
               "channel_id" => other.id,
               "request_id" => new.request_id,
               "state" => "failed",
               "path" => "/broken",
               "error_message" => "econnrefused",
               "started_at" => "2026-01-02T00:00:00.000000Z",
               "completed_at" => nil
             }

      assert oldest["attributes"]["path"] == "/ok"
      assert oldest["attributes"]["error_message"] == nil

      assert newest["links"] == %{
               "self" =>
                 "#{LightningWeb.Endpoint.url()}/api/channel_requests/#{new.id}"
             }
    end

    test "filters by channel, keeping the filter in the page links", %{
      conn: conn,
      project: project
    } do
      channel = insert(:channel, project: project)
      kept = log_request(channel)
      log_request(insert(:channel, project: project))

      body =
        conn
        |> get(
          ~p"/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}&page_size=5"
        )
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [kept.id]

      assert body["links"]["self"] ==
               "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}&page=1&page_size=5"
    end

    test "a channel_id that isn't a UUID is 400", %{conn: conn, project: project} do
      conn
      |> get(~p"/api/projects/#{project.id}/channel_requests?channel_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"parameter" => "channel_id"})
      ])
    end

    test "a viewer reads one request with the destination's response, redacted",
         %{conn: conn, project: project} do
      wam = insert(:webhook_auth_method, project: project, name: "CommCare key")
      channel = insert(:channel, project: project)

      request =
        log_request(channel,
          state: :success,
          client_auth_type: "api",
          client_webhook_auth_method: wam
        )

      insert(:channel_event,
        channel_request: request,
        request_query_string: "a=1",
        request_headers: [["x-api-key", "secret"], ["accept", "*/*"]],
        response_headers: [
          ["set-cookie", "s=1"],
          ["content-type", "application/json"]
        ]
      )

      attrs =
        conn
        |> get(~p"/api/channel_requests/#{request.id}")
        |> json_response(200)
        |> get_in(["data", "attributes"])

      assert attrs["client_auth"] == %{
               "type" => "api",
               "method_id" => wam.id,
               "method_name" => "CommCare key"
             }

      assert attrs["request"]["method"] == "POST"
      assert attrs["request"]["query_string"] == "a=1"

      assert attrs["request"]["headers"] == [
               ["x-api-key", "[REDACTED]"],
               ["accept", "*/*"]
             ]

      assert attrs["response"] == %{
               "status" => 200,
               "headers" => [
                 ["set-cookie", "[REDACTED]"],
                 ["content-type", "application/json"]
               ],
               "body" => ~s({"status":"ok"}),
               "body_size" => 15
             }

      assert attrs["error_category"] == nil
      assert attrs["destination_credential"] == nil
      assert attrs["channel_snapshot"]["name"] == channel.name
      assert attrs["wiped"] == false

      assert is_integer(attrs["timing"]["latency_us"]) or
               is_nil(attrs["timing"]["latency_us"])
    end

    test "a request in a project the caller can't see, or one that doesn't exist, is 403",
         %{conn: conn} do
      hidden = log_request(insert(:channel, project: insert(:project)))

      for id <- [hidden.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> get("/api/channel_requests/#{id}")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "sending through a channel made with the API" do
    setup %{conn: conn} do
      bypass = Bypass.open()
      %{conn: editor, project: project} = member_conn(conn, :editor)

      wam =
        insert(:webhook_auth_method,
          project: project,
          auth_type: :api,
          api_key: "client-key"
        )

      id = Ecto.UUID.generate()

      body = %{
        "name" => "story",
        "destination_url" => "http://localhost:#{bypass.port}",
        "client_auth_method_ids" => [wam.id]
      }

      assert editor |> put_channel(project.id, id, body) |> json_response(201)

      viewer =
        Phoenix.ConnTest.build_conn()
        |> put_req_header("accept", "application/json")
        |> LightningWeb.ConnHelpers.assign_bearer(
          insert(:user)
          |> tap(
            &insert(:project_user, project: project, user: &1, role: :viewer)
          )
        )

      %{
        bypass: bypass,
        editor: editor,
        viewer: viewer,
        project: project,
        id: id,
        body: body
      }
    end

    test "a client must match an auth method, each forwarded request is logged, and turning the channel off refuses requests",
         %{
           bypass: bypass,
           editor: editor,
           viewer: viewer,
           project: project,
           id: id,
           body: body
         } do
      Bypass.expect_once(bypass, "GET", "/hello", fn conn ->
        Plug.Conn.send_resp(conn, 200, "hi")
      end)

      refused = Phoenix.ConnTest.build_conn() |> get("/channels/#{id}/hello")
      assert_problem(refused, 401, :unauthenticated, [])

      ok =
        Phoenix.ConnTest.build_conn()
        |> put_req_header("x-api-key", "client-key")
        |> get("/channels/#{id}/hello")

      assert ok.status == 200
      assert ok.resp_body == "hi"

      log =
        viewer
        |> get(~p"/api/projects/#{project.id}/channel_requests?channel_id=#{id}")
        |> json_response(200)

      assert [%{"attributes" => %{"state" => "success", "path" => "/hello"}}] =
               log["data"]

      assert editor
             |> put_channel(project.id, id, Map.put(body, "enabled", false))
             |> json_response(200)

      disabled =
        Phoenix.ConnTest.build_conn()
        |> put_req_header("x-api-key", "client-key")
        |> get("/channels/#{id}/hello")

      assert_problem(disabled, 404, :not_found, [])
    end
  end
end
