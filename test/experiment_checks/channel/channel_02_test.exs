defmodule LightningWeb.ExperimentChecks.Channel.Channel02Test do
  @moduledoc """
  CHANNEL-02: Client can send a request through a channel to its destination.

  Route: `ANY /channels/:id`, `ANY /channels/:id/*path` (spec/channels.md,
  "Send a request through a channel").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Channels.ChannelRequest

  setup do
    {:ok, bypass: Bypass.open()}
  end

  @tag story: "CHANNEL-02", story_line: "story"
  test "CHANNEL-02 story a client's request goes to the destination and its answer comes back",
       %{conn: conn, bypass: bypass} do
    channel =
      insert(:channel,
        project: insert(:project),
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true
      )

    Bypass.expect_once(bypass, "POST", "/trackedEntityInstances", fn dest ->
      {:ok, body, dest} = Plug.Conn.read_body(dest)
      assert dest.query_string == "program=abc&page=2"
      assert Jason.decode!(body) == %{"name" => "Ada"}

      dest
      |> Plug.Conn.put_resp_header("x-destination", "yes")
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(201, ~s({"created":true}))
    end)

    # Sent as raw bytes straight to the endpoint, as a real client would, so
    # the body reaches the proxy unparsed.
    _ = conn

    resp =
      Plug.Test.conn(
        :post,
        "/channels/#{channel.id}/trackedEntityInstances?program=abc&page=2",
        Jason.encode!(%{"name" => "Ada"})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header(
        "content-length",
        "#{byte_size(Jason.encode!(%{"name" => "Ada"}))}"
      )
      |> LightningWeb.Endpoint.call(LightningWeb.Endpoint.init([]))

    assert resp.status == 201
    assert Jason.decode!(resp.resp_body) == %{"created" => true}
    assert get_resp_header(resp, "x-destination") == ["yes"]
    assert get_resp_header(resp, "x-frame-options") == ["DENY"]
  end

  @tag story: "CHANNEL-02", story_line: "req:1"
  test "CHANNEL-02 req:1 a client must match one of the channel's auth methods, if it has any",
       %{conn: conn, bypass: bypass} do
    project = insert(:project)
    api_key = "client-key-#{System.unique_integer([:positive])}"

    channel =
      insert(:channel,
        project: project,
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true,
        channel_auth_methods: [
          build(:channel_auth_method,
            role: :client,
            webhook_auth_method:
              build(:webhook_auth_method,
                project: project,
                auth_type: :api,
                api_key: api_key
              )
          ),
          build(:channel_auth_method,
            role: :client,
            webhook_auth_method:
              build(:webhook_auth_method,
                project: project,
                auth_type: :basic,
                username: "client-user",
                password: "client-pass"
              )
          )
        ]
      )

    # No credentials, and wrong credentials, are both refused before the
    # destination is called.
    for refused <- [
          conn,
          put_req_header(conn, "x-api-key", "wrong-key"),
          put_req_header(
            conn,
            "authorization",
            "Basic " <> Base.encode64("client-user:wrong")
          )
        ] do
      resp = get(refused, "/channels/#{channel.id}/data")
      assert_problem(resp, 401, :unauthenticated)

      assert get_resp_header(resp, "www-authenticate") == [
               ~s(ApiKey header="x-api-key")
             ]
    end

    # Either method lets the client through.
    Bypass.expect(bypass, "GET", "/data", fn dest ->
      Plug.Conn.send_resp(dest, 200, "through")
    end)

    resp =
      build_conn()
      |> put_req_header("x-api-key", api_key)
      |> get("/channels/#{channel.id}/data")

    assert resp.status == 200
    assert resp.resp_body == "through"

    resp =
      build_conn()
      |> put_req_header(
        "authorization",
        "Basic " <> Base.encode64("client-user:client-pass")
      )
      |> get("/channels/#{channel.id}/data")

    assert resp.status == 200
    assert resp.resp_body == "through"

    # A channel with no auth methods is open.
    open =
      insert(:channel,
        project: project,
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true
      )

    assert build_conn() |> get("/channels/#{open.id}/data") |> Map.get(:status) ==
             200
  end

  @tag story: "CHANNEL-02", story_line: "req:2"
  test "CHANNEL-02 req:2 each forwarded request is logged with its outcome",
       %{conn: conn, bypass: bypass} do
    channel =
      insert(:channel,
        project: insert(:project),
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true
      )

    Bypass.expect_once(bypass, "GET", "/ok", fn dest ->
      Plug.Conn.send_resp(dest, 200, "fine")
    end)

    assert get(conn, "/channels/#{channel.id}/ok").status == 200

    [first] = requests_for(channel.id)
    assert first.state == :success
    assert first.completed_at

    # The destination goes away: the request is still logged, as a failure.
    Bypass.down(bypass)

    resp = get(build_conn(), "/channels/#{channel.id}/gone")
    assert resp.status in [502, 504]

    states = channel.id |> requests_for() |> Enum.map(& &1.state)
    assert length(states) == 2
    assert :success in states
    assert Enum.any?(states, &(&1 in [:error, :timeout, :failed]))

    for request <- requests_for(channel.id) do
      refute request.state == :pending
      assert request.completed_at
    end
  end

  @tag story: "CHANNEL-02", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-02 cross:project.scheduled_for_deletion a channel in a project being deleted is not found",
       %{conn: conn, bypass: bypass} do
    channel =
      insert(:channel,
        project:
          insert(:project,
            scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
          ),
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true
      )

    # The destination must not be called; Bypass fails the test if it is.
    resp = get(conn, "/channels/#{channel.id}/anything")

    assert_problem(resp, 404, :not_found)
    assert requests_for(channel.id) == []
  end

  defp requests_for(channel_id) do
    from(r in ChannelRequest, where: r.channel_id == ^channel_id)
    |> Lightning.Repo.all()
  end
end
