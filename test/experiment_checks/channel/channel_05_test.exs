defmodule LightningWeb.ExperimentChecks.Channel.Channel05Test do
  @moduledoc """
  CHANNEL-05: Editor can turn a channel off and on.

  Route: `PUT /api/projects/:project_id/channels/:id` with `enabled`
  (spec/channels.md, "Create or replace a channel"), and the proxy route for
  what a disabled channel does.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Channels.Channel
  alias Lightning.ServiceAccount.AccessToken

  @tag story: "CHANNEL-05", story_line: "story"
  test "CHANNEL-05 story an editor turns a channel off and back on",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)
    channel = insert(:channel, project: project, enabled: true)

    resp =
      conn
      |> as_pat(editor)
      |> put_json(channel_path(project.id, channel.id), body(channel, false))

    assert resp.status == 200

    assert Jason.decode!(resp.resp_body)["data"]["attributes"]["enabled"] ==
             false

    refute Lightning.Repo.get!(Channel, channel.id).enabled

    resp =
      build_conn()
      |> as_pat(editor)
      |> put_json(channel_path(project.id, channel.id), body(channel, true))

    assert resp.status == 200
    assert Jason.decode!(resp.resp_body)["data"]["attributes"]["enabled"] == true
    assert Lightning.Repo.get!(Channel, channel.id).enabled
  end

  @tag story: "CHANNEL-05", story_line: "req:1"
  test "CHANNEL-05 req:1 a disabled channel refuses requests",
       %{conn: conn} do
    bypass = Bypass.open()
    editor = insert(:user)
    project = project_with(editor, :editor)

    channel =
      insert(:channel,
        project: project,
        destination_url: "http://localhost:#{bypass.port}",
        enabled: true
      )

    assert build_conn()
           |> as_pat(editor)
           |> put_json(
             channel_path(project.id, channel.id),
             body(channel, false)
           )
           |> Map.get(:status) == 200

    # Turned off: refused, and the destination is never called (Bypass fails
    # the test on an unexpected call).
    conn
    |> get("/channels/#{channel.id}/data")
    |> assert_problem(404, :not_found)

    # Turned back on: requests flow again.
    assert build_conn()
           |> as_pat(editor)
           |> put_json(channel_path(project.id, channel.id), body(channel, true))
           |> Map.get(:status) == 200

    Bypass.expect_once(bypass, "GET", "/data", fn dest ->
      Plug.Conn.send_resp(dest, 200, "back")
    end)

    resp = get(build_conn(), "/channels/#{channel.id}/data")
    assert resp.status == 200
    assert resp.resp_body == "back"
  end

  @tag story: "CHANNEL-05", story_line: "cross:role.none"
  test "CHANNEL-05 cross:role.none a non-collaborator can't turn a channel off and hears forbidden",
       %{conn: conn} do
    outsider = insert(:user)

    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    channel = insert(:channel, project: project, enabled: true)

    conn
    |> as_pat(outsider)
    |> put_json(channel_path(project.id, channel.id), body(channel, false))
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get!(Channel, channel.id).enabled
  end

  @tag story: "CHANNEL-05", story_line: "cross:auth.mfa_missing"
  test "CHANNEL-05 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    editor = insert(:user, mfa_enabled: false)
    project = project_with(editor, :editor, requires_mfa: true)
    channel = insert(:channel, project: project, enabled: true)

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, channel.id), body(channel, false))
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get!(Channel, channel.id).enabled
  end

  @tag story: "CHANNEL-05", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-05 cross:project.scheduled_for_deletion turning off a channel in a project being deleted is refused",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor, scheduled_deletion: scheduled_now())
    channel = insert(:channel, project: project, enabled: true)

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, channel.id), body(channel, false))
    |> assert_problem(409, :scheduled_for_deletion)

    assert Lightning.Repo.get!(Channel, channel.id).enabled
  end

  @tag story: "CHANNEL-05", story_line: "cross:auth.missing_grant"
  test "CHANNEL-05 cross:auth.missing_grant a token without the grant can't turn a channel off",
       %{conn: conn} do
    project = insert(:project)
    channel = insert(:channel, project: project, enabled: true)

    for {kind, caller} <- tokens_without_grant(conn, project) do
      resp =
        put_json(
          caller,
          channel_path(project.id, channel.id),
          body(channel, false)
        )

      assert_refused_without_grant(kind, resp)
    end

    assert Lightning.Repo.get!(Channel, channel.id).enabled
  end

  defp body(channel, enabled) do
    %{
      "name" => channel.name,
      "destination_url" => channel.destination_url,
      "enabled" => enabled,
      "client_auth_method_ids" => [],
      "destination_credential_id" => nil
    }
  end

  # ---- helpers (inlined so the file depends only on the base commit) ----

  defp as_pat(conn, user) do
    conn
    |> put_req_header(
      "authorization",
      "Bearer " <> Lightning.Accounts.generate_api_token(user)
    )
    |> put_req_header("accept", "application/json")
  end

  defp put_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(path, Jason.encode!(body))
  end

  defp project_with(user, role, attrs \\ []) do
    insert(
      :project,
      Keyword.merge([project_users: [%{user: user, role: role}]], attrs)
    )
  end

  defp scheduled_now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp channel_path(project_id, id),
    do: "/api/projects/#{project_id}/channels/#{id}"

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
