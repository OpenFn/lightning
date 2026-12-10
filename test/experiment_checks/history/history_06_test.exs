defmodule LightningWeb.ExperimentChecks.History.History06Test do
  @moduledoc """
  HISTORY-06: Editor can export history.

  Frozen black-box checks, written from the API spec only.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers, only: [insert_run: 3]
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]
  import Swoosh.TestAssertions

  import Ecto.Query

  defp api(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(api(conn), user), user}
  end

  defp export(conn, project, body \\ %{"filter" => %{}}),
    do:
      post(
        conn,
        "/api/projects/#{project.id}/history_exports",
        Jason.encode!(body)
      )

  defp file_count(project) do
    Repo.aggregate(
      from(f in Lightning.Projects.File, where: f.project_id == ^project.id),
      :count
    )
  end

  defp path_of(url) do
    %URI{path: path, query: query} = URI.parse(url)
    if query, do: "#{path}?#{query}", else: path
  end

  setup %{conn: conn} do
    project = insert(:project)
    {editor, user} = member(conn, project, :editor)
    insert_run(project, [state: :success], state: :success)
    %{conn: conn, project: project, editor: editor, user: user}
  end

  @tag story: "HISTORY-06", story_line: "story"
  test "HISTORY-06 story an editor exports history",
       %{editor: editor, project: project, user: user} do
    conn = export(editor, project)
    body = json_response(conn, 202)

    assert body["data"]["type"] == "history_exports"
    assert is_binary(body["data"]["id"])

    attrs = body["data"]["attributes"]
    # Spec: enqueued. The test env runs background jobs inline, so a build
    # may already have moved it on by the time it answers.
    assert attrs["state"] in ["enqueued", "in_progress", "completed"]
    assert attrs["created_by_id"] == user.id

    assert file_count(project) == 1

    shown =
      editor
      |> get("/api/projects/#{project.id}/history_exports/#{body["data"]["id"]}")
      |> json_response(200)

    assert shown["data"]["id"] == body["data"]["id"]
  end

  @tag story: "HISTORY-06", story_line: "req:1"
  test "HISTORY-06 req:1 requester is emailed when it is ready; any collaborator can download it",
       %{conn: conn, editor: editor, project: project, user: user} do
    id =
      editor |> export(project) |> json_response(202) |> get_in(["data", "id"])

    assert_email_sent(fn email ->
      Enum.any?(email.to, fn {_name, address} -> address == user.email end)
    end)

    {viewer, _} = member(conn, project, :viewer)

    listed =
      viewer
      |> get("/api/projects/#{project.id}/history_exports")
      |> json_response(200)

    assert id in Enum.map(listed["data"], & &1["id"])

    shown =
      viewer
      |> get("/api/projects/#{project.id}/history_exports/#{id}")
      |> json_response(200)

    attrs = shown["data"]["attributes"]
    assert attrs["state"] == "completed"
    assert is_binary(attrs["filename"])
    assert is_binary(attrs["download_url"])
    assert attrs["created_by_id"] == user.id

    download = get(viewer, path_of(attrs["download_url"]))
    assert download.status in [200, 302, 303, 307]
  end

  @tag story: "HISTORY-06", story_line: "cross:role.none"
  test "HISTORY-06 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project} do
    stranger = assign_bearer(api(conn), insert(:user))

    stranger |> export(project) |> assert_problem(403, :forbidden)
    assert file_count(project) == 0
  end

  @tag story: "HISTORY-06", story_line: "cross:auth.mfa_missing"
  test "HISTORY-06 cross:auth.mfa_missing an editor without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    {editor, _} = member(conn, guarded, :editor)

    editor |> export(guarded) |> assert_problem(403, :forbidden)
    assert file_count(guarded) == 0
  end

  @tag story: "HISTORY-06", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-06 cross:project.scheduled_for_deletion a project being deleted is refused",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    {editor, _} = member(conn, doomed, :editor)

    editor |> export(doomed) |> assert_problem(409, :scheduled_for_deletion)
    assert file_count(doomed) == 0
  end

  @tag story: "HISTORY-06", story_line: "cross:auth.missing_grant"
  test "HISTORY-06 cross:auth.missing_grant a token without the needed grant is refused",
       %{conn: conn, project: project} do
    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    conn = export(token_conn, project)
    assert conn.status == 403

    assert Jason.decode!(conn.resp_body)["code"] in [
             "insufficient_scope",
             "forbidden"
           ]

    assert file_count(project) == 0
  end
end
