defmodule LightningWeb.API.V3.Channels.ThroughTheProxyTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ChannelProxyHelpers
  import LightningWeb.API.ChannelsHelpers
  import Plug.Test, only: [conn: 2]

  setup %{conn: conn} do
    context = channel_callers(conn)
    Map.put(context, :bypass, Bypass.open())
  end

  defp put_channel(caller, project, id, attributes) do
    caller
    |> put(
      ~p"/api/v3/projects/#{project}/channels/#{id}",
      channel_document(attributes)
    )
    |> saved_body()
  end

  defp saved_body(conn) do
    assert conn.status in [200, 201], conn.resp_body
    Jason.decode!(conn.resp_body)
  end

  defp proxy(channel_id, key) do
    conn = conn(:get, "/channels/#{channel_id}/thing")
    conn = if key, do: put_req_header(conn, "x-api-key", key), else: conn
    send_to_endpoint(conn)
  end

  test "a channel made through the API forwards only clients that match its auth, logs each request, and refuses once turned off",
       %{project: project, members: members, bypass: bypass} do
    wam =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :api,
        api_key: "right-key"
      )

    id = Ecto.UUID.generate()

    attributes = %{
      "name" => "proxy",
      "destination_url" => "http://localhost:#{bypass.port}",
      "client_auth_method_ids" => [wam.id]
    }

    put_channel(members.editor, project, id, attributes)

    Bypass.expect_once(bypass, "GET", "/thing", fn conn ->
      Plug.Conn.send_resp(conn, 200, "from the destination")
    end)

    assert %{status: 200, resp_body: "from the destination"} =
             proxy(id, "right-key")

    assert proxy(id, "wrong-key").status == 401
    assert proxy(id, nil).status == 401

    log =
      members.viewer
      |> get(~p"/api/v3/projects/#{project}/channel_requests?channel_id=#{id}")
      |> json_response(200)

    assert [%{"attributes" => %{"state" => "success", "path" => "/thing"}}] =
             log["data"]

    off =
      put_channel(
        members.editor,
        project,
        id,
        Map.put(attributes, "enabled", false)
      )

    assert off["data"]["attributes"]["enabled"] == false
    assert proxy(id, "right-key").status == 404

    Bypass.expect_once(bypass, "GET", "/thing", fn conn ->
      Plug.Conn.send_resp(conn, 200, "back on")
    end)

    put_channel(
      members.editor,
      project,
      id,
      Map.put(attributes, "enabled", true)
    )

    assert proxy(id, "right-key").status == 200
  end
end
