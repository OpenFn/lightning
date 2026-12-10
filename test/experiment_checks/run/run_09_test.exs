defmodule LightningWeb.ExperimentChecks.Run.Run09Test do
  @moduledoc """
  Frozen checks for RUN-09: an editor can name a dataclip so it can be reused
  as input.

  Route: `PATCH /api/dataclips/:id` with `{"name": …}`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo

  @prefix "/api"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp json_patch(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> patch(path, Jason.encode!(body))
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    assign_bearer(conn, user)
  end

  defp problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["code"] == code
    body
  end

  defp output_in(project) do
    insert(:dataclip,
      project: project,
      type: :step_result,
      body: %{"data" => %{"patient" => "out"}}
    )
  end

  defp name_of(dataclip), do: Repo.get!(Dataclip, dataclip.id).name

  @tag story: "RUN-09", story_line: "story"
  test "RUN-09 story an editor names a dataclip so it can be reused as input",
       %{conn: conn} do
    project = insert(:project)
    dataclip = output_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_patch(conn, "#{@prefix}/dataclips/#{dataclip.id}", %{
        "name" => "known good patient"
      })

    assert %{
             "data" => %{
               "type" => "dataclips",
               "id" => id,
               "attributes" => %{"name" => "known good patient"}
             }
           } = json_response(conn, 200)

    assert id == dataclip.id
    assert name_of(dataclip) == "known good patient"
  end

  @tag story: "RUN-09", story_line: "cross:role.none"
  test "RUN-09 cross:role.none a caller who is not a collaborator is refused 403 and the name is unchanged",
       %{conn: conn} do
    project = insert(:project)
    dataclip = output_in(project)
    conn = assign_bearer(conn, insert(:user))

    conn
    |> json_patch("#{@prefix}/dataclips/#{dataclip.id}", %{"name" => "mine"})
    |> problem(403, "forbidden")

    assert is_nil(name_of(dataclip))
  end

  @tag story: "RUN-09", story_line: "cross:auth.mfa_missing"
  test "RUN-09 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403",
       %{conn: conn} do
    project = insert(:project, requires_mfa: true)
    dataclip = output_in(project)
    conn = member(conn, project, :editor)

    conn
    |> json_patch("#{@prefix}/dataclips/#{dataclip.id}", %{"name" => "mine"})
    |> problem(403, "forbidden")

    assert is_nil(name_of(dataclip))
  end

  @tag story: "RUN-09", story_line: "cross:project.scheduled_for_deletion"
  test "RUN-09 cross:project.scheduled_for_deletion a dataclip in a project scheduled for deletion cannot be named",
       %{conn: conn} do
    project =
      insert(:project,
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    dataclip = output_in(project)
    conn = member(conn, project, :editor)

    conn =
      json_patch(conn, "#{@prefix}/dataclips/#{dataclip.id}", %{"name" => "mine"})

    assert conn.status in [403, 404, 409],
           "expected a refusal, got #{conn.status}: #{conn.resp_body}"

    assert Jason.decode!(conn.resp_body)["code"] in [
             "forbidden",
             "not_found",
             "scheduled_for_deletion"
           ]

    assert is_nil(name_of(dataclip))
  end

  @tag story: "RUN-09", story_line: "cross:auth.missing_grant"
  test "RUN-09 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    dataclip = output_in(project)

    conn =
      assign_bearer(
        conn,
        insert(:project_repo_connection, project: project).access_token
      )

    conn
    |> json_patch("#{@prefix}/dataclips/#{dataclip.id}", %{"name" => "mine"})
    |> problem(403, "insufficient_scope")

    assert is_nil(name_of(dataclip))
  end
end
