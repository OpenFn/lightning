defmodule LightningWeb.ExperimentChecks.Channel.Channel03Test do
  @moduledoc """
  CHANNEL-03: Viewer can review a channel's request log.

  Routes: `GET /api/projects/:project_id/channel_requests` and
  `GET /api/channel_requests/:id` (spec/channels.md, "List channel requests"
  and "Get a channel request").
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.ServiceAccount.AccessToken

  @tag story: "CHANNEL-03", story_line: "story"
  test "CHANNEL-03 story a viewer lists a channel's request log",
       %{conn: conn} do
    viewer = insert(:user)
    project = project_with(viewer, :viewer)
    channel = insert(:channel, project: project)
    other_channel = insert(:channel, project: project)

    older = seed_request(channel, state: :success, started_at: ago(120))
    newer = seed_request(channel, state: :failed, started_at: ago(60))
    elsewhere = seed_request(other_channel, state: :success, started_at: ago(30))

    # The whole project's log, newest first.
    resp =
      conn
      |> as_pat(viewer)
      |> get("/api/projects/#{project.id}/channel_requests")

    assert resp.status == 200
    entries = Jason.decode!(resp.resp_body)["data"]
    assert Enum.map(entries, & &1["id"]) == [elsewhere.id, newer.id, older.id]

    entry = Enum.find(entries, &(&1["id"] == newer.id))
    assert entry["type"] == "channel_requests"
    assert entry["attributes"]["channel_id"] == channel.id
    assert entry["attributes"]["request_id"] == newer.request_id
    assert entry["attributes"]["state"] == "failed"

    # One channel's log.
    resp =
      build_conn()
      |> as_pat(viewer)
      |> get(
        "/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}"
      )

    assert resp.status == 200

    assert Jason.decode!(resp.resp_body)["data"] |> Enum.map(& &1["id"]) ==
             [newer.id, older.id]

    # And one request on its own.
    resp =
      build_conn()
      |> as_pat(viewer)
      |> get("/api/channel_requests/#{older.id}")

    assert resp.status == 200
    data = Jason.decode!(resp.resp_body)["data"]
    assert data["id"] == older.id
    assert data["attributes"]["channel_id"] == channel.id
    assert data["attributes"]["state"] == "success"
  end

  @tag story: "CHANNEL-03", story_line: "req:1"
  test "CHANNEL-03 req:1 the log shows the destination's response or the error",
       %{conn: conn} do
    viewer = insert(:user)
    project = project_with(viewer, :viewer)
    channel = insert(:channel, project: project)

    answered = seed_request(channel, state: :success, started_at: ago(60))

    insert(:channel_event,
      channel_request: answered,
      type: :destination_response,
      request_method: "GET",
      request_path: "/patients",
      response_status: 201,
      response_body_preview: ~s({"status":"created"}),
      response_body_size: 20
    )

    failed = seed_request(channel, state: :error, started_at: ago(30))

    insert(:channel_error_event,
      channel_request: failed,
      request_method: "GET",
      request_path: "/patients",
      error_message: "econnrefused"
    )

    # The list carries the error message.
    resp =
      conn
      |> as_pat(viewer)
      |> get(
        "/api/projects/#{project.id}/channel_requests?channel_id=#{channel.id}"
      )

    assert resp.status == 200
    entries = Jason.decode!(resp.resp_body)["data"]

    failed_entry = Enum.find(entries, &(&1["id"] == failed.id))
    assert failed_entry["attributes"]["error_message"] == "econnrefused"

    answered_entry = Enum.find(entries, &(&1["id"] == answered.id))
    assert answered_entry["attributes"]["error_message"] == nil
    assert answered_entry["attributes"]["path"] == "/patients"

    # A request the destination answered shows that answer.
    resp =
      build_conn()
      |> as_pat(viewer)
      |> get("/api/channel_requests/#{answered.id}")

    assert resp.status == 200
    attributes = Jason.decode!(resp.resp_body)["data"]["attributes"]
    assert attributes["response"]["status"] == 201
    assert attributes["response"]["body"] =~ "created"

    # A request that failed shows the error.
    resp =
      build_conn()
      |> as_pat(viewer)
      |> get("/api/channel_requests/#{failed.id}")

    assert resp.status == 200
    attributes = Jason.decode!(resp.resp_body)["data"]["attributes"]
    assert attributes["state"] == "error"
    assert attributes["error_message"] == "econnrefused"
    assert attributes["error_category"] == "transport"
  end

  @tag story: "CHANNEL-03", story_line: "cross:role.none"
  test "CHANNEL-03 cross:role.none a non-collaborator can't read the log and hears forbidden",
       %{conn: conn} do
    outsider = insert(:user)

    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    request = seed_request(insert(:channel, project: project), state: :success)

    conn
    |> as_pat(outsider)
    |> get("/api/projects/#{project.id}/channel_requests")
    |> assert_problem(403, :forbidden)

    build_conn()
    |> as_pat(outsider)
    |> get("/api/channel_requests/#{request.id}")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "CHANNEL-03", story_line: "cross:auth.mfa_missing"
  test "CHANNEL-03 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused",
       %{conn: conn} do
    viewer = insert(:user, mfa_enabled: false)
    project = project_with(viewer, :viewer, requires_mfa: true)
    request = seed_request(insert(:channel, project: project), state: :success)

    conn
    |> as_pat(viewer)
    |> get("/api/projects/#{project.id}/channel_requests")
    |> assert_problem(403, :forbidden)

    build_conn()
    |> as_pat(viewer)
    |> get("/api/channel_requests/#{request.id}")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "CHANNEL-03", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-03 cross:project.scheduled_for_deletion the log of a project being deleted is refused",
       %{conn: conn} do
    viewer = insert(:user)
    project = project_with(viewer, :viewer, scheduled_deletion: scheduled_now())
    seed_request(insert(:channel, project: project), state: :success)

    conn
    |> as_pat(viewer)
    |> get("/api/projects/#{project.id}/channel_requests")
    |> assert_problem(409, :scheduled_for_deletion)
  end

  @tag story: "CHANNEL-03", story_line: "cross:auth.missing_grant"
  test "CHANNEL-03 cross:auth.missing_grant a token without the grant can't read the log",
       %{conn: conn} do
    project = insert(:project)
    request = seed_request(insert(:channel, project: project), state: :success)

    for {kind, caller} <- tokens_without_grant(conn, project) do
      assert_refused_without_grant(
        kind,
        get(caller, "/api/projects/#{project.id}/channel_requests")
      )

      assert_refused_without_grant(
        kind,
        get(caller, "/api/channel_requests/#{request.id}")
      )
    end
  end

  defp seed_request(channel, attrs) do
    snapshot =
      Lightning.Repo.get_by(Lightning.Channels.ChannelSnapshot,
        channel_id: channel.id
      ) ||
        insert(:channel_snapshot,
          channel: channel,
          name: channel.name,
          destination_url: channel.destination_url
        )

    insert(
      :channel_request,
      Keyword.merge(
        [
          channel: channel,
          channel_snapshot: snapshot,
          started_at: DateTime.utc_now(),
          completed_at: DateTime.utc_now()
        ],
        attrs
      )
    )
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  # ---- helpers (inlined so the file depends only on the base commit) ----

  defp as_pat(conn, user) do
    conn
    |> put_req_header(
      "authorization",
      "Bearer " <> Lightning.Accounts.generate_api_token(user)
    )
    |> put_req_header("accept", "application/json")
  end

  defp project_with(user, role, attrs \\ []) do
    insert(
      :project,
      Keyword.merge([project_users: [%{user: user, role: role}]], attrs)
    )
  end

  defp scheduled_now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # Callers holding a token that carries no grant for this route: the service
  # account with every scope it can be issued, and a GitHub sync token, which
  # holds only `projects:provision`.
  defp tokens_without_grant(conn, project) do
    {service_account, _account} =
      with_service_account(conn, AccessToken.scopes())

    sync =
      conn
      |> put_req_header(
        "authorization",
        "Bearer " <>
          insert(:project_repo_connection, project: project).access_token
      )

    [
      {:service_account,
       put_req_header(service_account, "accept", "application/json")},
      {:github_sync, put_req_header(sync, "accept", "application/json")}
    ]
  end

  defp assert_refused_without_grant(kind, resp) do
    assert resp.status == 403
    body = Jason.decode!(resp.resp_body)

    case kind do
      :service_account -> assert body["code"] == "forbidden"
      :github_sync -> assert body["code"] in ["forbidden", "insufficient_scope"]
    end
  end
end
