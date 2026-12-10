defmodule LightningWeb.ExperimentChecks.Channel.Channel04Test do
  @moduledoc """
  CHANNEL-04: Editor can edit a channel.

  Route: `PUT /api/projects/:project_id/channels/:id` on an existing channel
  (spec/channels.md, "Create or replace a channel").
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Channels.Channel
  alias Lightning.ServiceAccount.AccessToken

  @tag story: "CHANNEL-04", story_line: "story"
  test "CHANNEL-04 story an editor edits a channel's configuration",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)

    channel =
      insert(:channel,
        project: project,
        name: "before",
        destination_url: "https://before.example.org"
      )

    version_before = Lightning.Repo.get!(Channel, channel.id).lock_version

    resp =
      conn
      |> as_pat(editor)
      |> put_json(channel_path(project.id, channel.id), %{
        "name" => "after",
        "destination_url" => "https://after.example.org/api",
        "enabled" => true,
        "client_auth_method_ids" => [],
        "destination_credential_id" => nil
      })

    assert resp.status == 200
    data = Jason.decode!(resp.resp_body)["data"]
    assert data["id"] == channel.id
    assert data["type"] == "channels"
    assert data["attributes"]["name"] == "after"

    assert data["attributes"]["destination_url"] ==
             "https://after.example.org/api"

    assert data["attributes"]["lock_version"] > version_before

    row = Lightning.Repo.get!(Channel, channel.id)
    assert row.name == "after"
    assert row.destination_url == "https://after.example.org/api"
    assert row.lock_version > version_before

    # Reading it back shows the edit.
    resp =
      build_conn()
      |> as_pat(editor)
      |> get(channel_path(project.id, channel.id))

    assert resp.status == 200
    assert Jason.decode!(resp.resp_body)["data"]["attributes"]["name"] == "after"
  end

  @tag story: "CHANNEL-04", story_line: "cross:role.none"
  test "CHANNEL-04 cross:role.none a non-collaborator can't edit a channel and hears forbidden",
       %{conn: conn} do
    outsider = insert(:user)

    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    channel = insert(:channel, project: project, name: "untouched")

    conn
    |> as_pat(outsider)
    |> put_json(channel_path(project.id, channel.id), %{
      "name" => "touched",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get!(Channel, channel.id).name == "untouched"
  end

  @tag story: "CHANNEL-04", story_line: "cross:auth.mfa_missing"
  test "CHANNEL-04 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    editor = insert(:user, mfa_enabled: false)
    project = project_with(editor, :editor, requires_mfa: true)
    channel = insert(:channel, project: project, name: "untouched")

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, channel.id), %{
      "name" => "touched",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(403, :forbidden)

    assert Lightning.Repo.get!(Channel, channel.id).name == "untouched"
  end

  @tag story: "CHANNEL-04", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-04 cross:project.scheduled_for_deletion editing a channel in a project being deleted is refused",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor, scheduled_deletion: scheduled_now())
    channel = insert(:channel, project: project, name: "untouched")

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, channel.id), %{
      "name" => "touched",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(409, :scheduled_for_deletion)

    assert Lightning.Repo.get!(Channel, channel.id).name == "untouched"
  end

  @tag story: "CHANNEL-04", story_line: "cross:auth.missing_grant"
  test "CHANNEL-04 cross:auth.missing_grant a token without the grant can't edit a channel",
       %{conn: conn} do
    project = insert(:project)
    channel = insert(:channel, project: project, name: "untouched")

    for {kind, caller} <- tokens_without_grant(conn, project) do
      resp =
        put_json(caller, channel_path(project.id, channel.id), %{
          "name" => "touched-#{kind}",
          "destination_url" => "https://example.org"
        })

      assert_refused_without_grant(kind, resp)
    end

    assert Lightning.Repo.get!(Channel, channel.id).name == "untouched"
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
