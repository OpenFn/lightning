defmodule LightningWeb.ExperimentChecks.Channel.Channel06Test do
  @moduledoc """
  CHANNEL-06: Editor can delete a channel.

  Route: `DELETE /api/projects/:project_id/channels/:id` (spec/channels.md,
  "Delete a channel").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Channels.{Channel, ChannelEvent, ChannelRequest}
  alias Lightning.ServiceAccount.AccessToken

  @tag story: "CHANNEL-06", story_line: "story"
  test "CHANNEL-06 story an editor deletes a channel",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)
    channel = insert(:channel, project: project)
    kept = insert(:channel, project: project)

    resp =
      conn
      |> as_pat(editor)
      |> delete(channel_path(project.id, channel.id))

    assert resp.status == 204
    assert resp.resp_body == ""

    refute Lightning.Repo.get(Channel, channel.id)
    assert Lightning.Repo.get(Channel, kept.id)

    build_conn()
    |> as_pat(editor)
    |> get(channel_path(project.id, channel.id))
    |> assert_problem(404, :not_found)
  end

  @tag story: "CHANNEL-06", story_line: "req:1"
  test "CHANNEL-06 req:1 deletion is immediate and removes the channel's request log",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)
    channel = insert(:channel, project: project)
    kept = insert(:channel, project: project)

    requests = for _ <- 1..3, do: seed_request(channel)
    kept_request = seed_request(kept)

    resp =
      conn
      |> as_pat(editor)
      |> delete(channel_path(project.id, channel.id))

    assert resp.status == 204

    # Gone at once: no later job is needed.
    refute Lightning.Repo.get(Channel, channel.id)

    assert from(r in ChannelRequest, where: r.channel_id == ^channel.id)
           |> Lightning.Repo.aggregate(:count) == 0

    request_ids = Enum.map(requests, & &1.id)

    assert from(e in ChannelEvent, where: e.channel_request_id in ^request_ids)
           |> Lightning.Repo.aggregate(:count) == 0

    # Another channel's log is untouched.
    assert Lightning.Repo.get(ChannelRequest, kept_request.id)

    # The channel no longer takes requests, and its log can't be read.
    build_conn()
    |> get("/channels/#{channel.id}/anything")
    |> assert_problem(404, :not_found)

    build_conn()
    |> as_pat(editor)
    |> get("/api/channel_requests/#{hd(requests).id}")
    |> assert_problem(404, :not_found)
  end

  @tag story: "CHANNEL-06", story_line: "cross:role.none"
  test "CHANNEL-06 cross:role.none a non-collaborator can't delete a channel and hears forbidden",
       %{conn: conn} do
    outsider = insert(:user)

    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    channel = insert(:channel, project: project)

    conn
    |> as_pat(outsider)
    |> delete(channel_path(project.id, channel.id))
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get(Channel, channel.id)
  end

  @tag story: "CHANNEL-06", story_line: "cross:auth.mfa_missing"
  test "CHANNEL-06 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    editor = insert(:user, mfa_enabled: false)
    project = project_with(editor, :editor, requires_mfa: true)
    channel = insert(:channel, project: project)

    conn
    |> as_pat(editor)
    |> delete(channel_path(project.id, channel.id))
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get(Channel, channel.id)
  end

  @tag story: "CHANNEL-06", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-06 cross:project.scheduled_for_deletion deleting a channel in a project being deleted is refused",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor, scheduled_deletion: scheduled_now())
    channel = insert(:channel, project: project)

    conn
    |> as_pat(editor)
    |> delete(channel_path(project.id, channel.id))
    |> assert_problem(409, :scheduled_for_deletion)

    assert Lightning.Repo.get(Channel, channel.id)
  end

  @tag story: "CHANNEL-06", story_line: "cross:auth.missing_grant"
  test "CHANNEL-06 cross:auth.missing_grant a token without the grant can't delete a channel",
       %{conn: conn} do
    project = insert(:project)
    channel = insert(:channel, project: project)

    for {kind, caller} <- tokens_without_grant(conn, project) do
      assert_refused_without_grant(
        kind,
        delete(caller, channel_path(project.id, channel.id))
      )
    end

    assert Lightning.Repo.get(Channel, channel.id)
  end

  defp seed_request(channel) do
    snapshot =
      Lightning.Repo.get_by(Lightning.Channels.ChannelSnapshot,
        channel_id: channel.id
      ) ||
        insert(:channel_snapshot,
          channel: channel,
          name: channel.name,
          destination_url: channel.destination_url
        )

    request =
      insert(:channel_request,
        channel: channel,
        channel_snapshot: snapshot,
        state: :success,
        completed_at: DateTime.utc_now()
      )

    insert(:channel_event, channel_request: request)
    request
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
