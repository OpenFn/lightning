defmodule LightningWeb.ExperimentChecks.Channel.Channel01Test do
  @moduledoc """
  CHANNEL-01: Editor can create a channel to a destination URL.

  Route: `PUT /api/projects/:project_id/channels/:id` (spec/channels.md,
  "Create or replace a channel").
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.ServiceAccount.AccessToken

  @tag story: "CHANNEL-01", story_line: "story"
  test "CHANNEL-01 story an editor creates a channel to a destination URL at the id they chose",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)
    id = Ecto.UUID.generate()

    resp =
      conn
      |> as_pat(editor)
      |> put_json(channel_path(project.id, id), %{
        "name" => "dhis2-proxy",
        "destination_url" => "https://dhis2.example.org/api"
      })

    assert resp.status == 201
    body = Jason.decode!(resp.resp_body)

    assert body["data"]["type"] == "channels"
    assert body["data"]["id"] == id
    attributes = body["data"]["attributes"]
    assert attributes["name"] == "dhis2-proxy"
    assert attributes["destination_url"] == "https://dhis2.example.org/api"
    assert attributes["enabled"] == true
    assert attributes["client_auth_method_ids"] == []
    assert attributes["destination_credential_id"] == nil
    assert is_binary(attributes["url"])
    assert attributes["url"] =~ "/channels/#{id}"

    row = Lightning.Repo.get(Lightning.Channels.Channel, id)
    assert row
    assert row.project_id == project.id
    assert row.name == "dhis2-proxy"
    assert row.destination_url == "https://dhis2.example.org/api"
    assert row.enabled
  end

  @tag story: "CHANNEL-01", story_line: "req:1"
  test "CHANNEL-01 req:1 client and destination authentication are set separately",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor)

    client_method =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :api,
        api_key: "client-key-#{System.unique_integer([:positive])}"
      )

    credential =
      insert(:credential, schema: "http", name: "destination", user: editor)

    insert(:project_credential, project: project, credential: credential)

    # Client authentication only.
    client_only = Ecto.UUID.generate()

    resp =
      conn
      |> as_pat(editor)
      |> put_json(channel_path(project.id, client_only), %{
        "name" => "client-only",
        "destination_url" => "https://example.org/a",
        "client_auth_method_ids" => [client_method.id],
        "destination_credential_id" => nil
      })

    assert resp.status == 201
    attributes = Jason.decode!(resp.resp_body)["data"]["attributes"]
    assert attributes["client_auth_method_ids"] == [client_method.id]
    assert attributes["destination_credential_id"] == nil

    # Destination authentication only.
    destination_only = Ecto.UUID.generate()

    resp =
      build_conn()
      |> as_pat(editor)
      |> put_json(channel_path(project.id, destination_only), %{
        "name" => "destination-only",
        "destination_url" => "https://example.org/b",
        "client_auth_method_ids" => [],
        "destination_credential_id" => credential.id
      })

    assert resp.status == 201
    attributes = Jason.decode!(resp.resp_body)["data"]["attributes"]
    assert attributes["client_auth_method_ids"] == []
    assert attributes["destination_credential_id"] == credential.id

    # The two are stored apart: client methods as :client rows, the
    # destination credential as a :destination row.
    roles = fn channel_id ->
      from(m in Lightning.Channels.ChannelAuthMethod,
        where: m.channel_id == ^channel_id,
        select: m.role
      )
      |> Lightning.Repo.all()
      |> Enum.sort()
    end

    assert roles.(client_only) == [:client]
    assert roles.(destination_only) == [:destination]
  end

  @tag story: "CHANNEL-01", story_line: "cross:role.none"
  test "CHANNEL-01 cross:role.none a non-collaborator can't create a channel and hears forbidden",
       %{conn: conn} do
    outsider = insert(:user)

    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    id = Ecto.UUID.generate()

    conn
    |> as_pat(outsider)
    |> put_json(channel_path(project.id, id), %{
      "name" => "nope",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(403, :forbidden)

    refute Lightning.Repo.get(Lightning.Channels.Channel, id)
  end

  @tag story: "CHANNEL-01", story_line: "cross:auth.mfa_missing"
  test "CHANNEL-01 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused",
       %{conn: conn} do
    editor = insert(:user, mfa_enabled: false)
    project = project_with(editor, :editor, requires_mfa: true)
    id = Ecto.UUID.generate()

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, id), %{
      "name" => "mfa",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(403, :forbidden)

    refute Lightning.Repo.get(Lightning.Channels.Channel, id)
  end

  @tag story: "CHANNEL-01", story_line: "cross:project.scheduled_for_deletion"
  test "CHANNEL-01 cross:project.scheduled_for_deletion creating a channel in a project being deleted is refused",
       %{conn: conn} do
    editor = insert(:user)
    project = project_with(editor, :editor, scheduled_deletion: scheduled_now())
    id = Ecto.UUID.generate()

    conn
    |> as_pat(editor)
    |> put_json(channel_path(project.id, id), %{
      "name" => "late",
      "destination_url" => "https://example.org"
    })
    |> assert_problem(409, :scheduled_for_deletion)

    refute Lightning.Repo.get(Lightning.Channels.Channel, id)
  end

  @tag story: "CHANNEL-01", story_line: "cross:auth.missing_grant"
  test "CHANNEL-01 cross:auth.missing_grant a token without the grant can't create a channel",
       %{conn: conn} do
    project = insert(:project)

    for {kind, caller} <- tokens_without_grant(conn, project) do
      id = Ecto.UUID.generate()

      resp =
        put_json(caller, channel_path(project.id, id), %{
          "name" => "grantless-#{kind}",
          "destination_url" => "https://example.org"
        })

      assert_refused_without_grant(kind, resp)
      refute Lightning.Repo.get(Lightning.Channels.Channel, id)
    end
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
