defmodule LightningWeb.API.Channels.ProxyingTest do
  @moduledoc """
  A channel set up and switched through the API, used by a client through
  `/channels/:id`, and its log read back through the API. The proxy's own
  rules are held by the `channel_proxy_*` tests under `plugs/`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ChannelProxyHelpers, only: [send_to_endpoint: 1]
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  setup do
    {project, users} = project_with_members()
    %{project: project, users: users, bypass: Bypass.open()}
  end

  defp through_channel(id, key) do
    Plug.Test.conn(:get, "/channels/#{id}/patients")
    |> then(&if(key, do: put_req_header(&1, "x-api-key", key), else: &1))
    |> send_to_endpoint()
  end

  test "a client with a matching key is forwarded, refused without one, and each forwarded request is logged",
       %{project: project, users: users, bypass: bypass} do
    wam =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :api,
        api_key: "client-key"
      )

    id = Ecto.UUID.generate()

    created =
      build_conn()
      |> as(users.editor)
      |> put_channel(project.id, id, %{
        "name" => "proxy",
        "destination_url" => "http://localhost:#{bypass.port}",
        "client_auth_method_ids" => [wam.id]
      })

    assert json_response(created, 201)

    Bypass.expect_once(bypass, "GET", "/patients", fn conn ->
      Plug.Conn.send_resp(conn, 200, "forwarded")
    end)

    ok = through_channel(id, "client-key")
    assert ok.status == 200
    assert ok.resp_body == "forwarded"

    refused = through_channel(id, nil)

    assert_unauthenticated(refused, :unauthenticated, [
      ~s(ApiKey header="x-api-key")
    ])

    log =
      build_conn()
      |> as(users.viewer)
      |> get("/api/projects/#{project.id}/channel_requests?channel_id=#{id}")

    assert [%{"attributes" => %{"state" => "success", "path" => "/patients"}}] =
             json_response(log, 200)["data"]
  end

  test "a channel turned off refuses requests, and turned on again forwards them",
       %{project: project, users: users, bypass: bypass} do
    channel =
      insert(:channel,
        project: project,
        destination_url: "http://localhost:#{bypass.port}"
      )

    body = %{
      "name" => channel.name,
      "destination_url" => channel.destination_url
    }

    off =
      build_conn()
      |> as(users.editor)
      |> put_channel(project.id, channel.id, Map.put(body, "enabled", false))

    assert json_response(off, 200)
    assert_problem(through_channel(channel.id, nil), 404, :not_found, [])

    on =
      build_conn()
      |> as(users.editor)
      |> put_channel(project.id, channel.id, Map.put(body, "enabled", true))

    assert json_response(on, 200)

    Bypass.expect_once(bypass, "GET", "/patients", fn conn ->
      Plug.Conn.send_resp(conn, 200, "back")
    end)

    assert through_channel(channel.id, nil).status == 200
  end
end
