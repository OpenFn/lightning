Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Ai.Ai05Test do
  @moduledoc """
  AI-05: Viewer can return to earlier assistant conversations.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Ai.Helpers,
    except: [assert_problem: 3]

  alias Lightning.Repo
  alias LightningWeb.ExperimentChecks.Ai.Helpers

  @moduletag :capture_log

  setup do
    ai_on()
    project = insert(:project)
    {viewer, conn} = member(project, :viewer)
    %{project: project, viewer: viewer, conn: conn, workflow: workflow(project)}
  end

  defp list(conn, project, wf),
    do: get(conn, "/api/projects/#{project.id}/ai_sessions?workflow_id=#{wf.id}")

  defp touch(session, seconds_ago) do
    at = DateTime.utc_now() |> DateTime.add(-seconds_ago, :second) |> DateTime.truncate(:second)
    session |> Ecto.Changeset.change(updated_at: at) |> Repo.update!()
  end

  @tag story: "AI-05", story_line: "story"
  test "AI-05 story a viewer lists their earlier conversations newest first and reopens one with its messages oldest first",
       %{conn: conn, project: project, viewer: viewer, workflow: wf} do
    older =
      workflow_session(project, wf, viewer, [
        [role: :user, content: "first question"],
        [role: :assistant, content: "first answer"]
      ])
      |> touch(600)

    newer = workflow_session(project, wf, viewer, [[role: :user, content: "later"]]) |> touch(60)

    listed = list(conn, project, wf)
    assert listed.status == 200, listed.resp_body
    assert Enum.map(resources(listed), & &1["id"]) == [newer.id, older.id]

    reopened = get(conn, "/api/ai_sessions/#{older.id}")
    assert reopened.status == 200, reopened.resp_body
    session = resource(reopened)
    assert session["id"] == older.id
    assert session["kind"] == "workflow"
    assert session["workflow_id"] == wf.id

    assert Enum.map(session["messages"], &{&1["role"], &1["content"]}) == [
             {"user", "first question"},
             {"assistant", "first answer"}
           ]
  end

  @tag story: "AI-05", story_line: "req:1"
  test "AI-05 req:1 a conversation one collaborator started is listed and readable by every other collaborator",
       %{project: project, workflow: wf} do
    {author, _} = member(project, :editor)
    session = workflow_session(project, wf, author, [[role: :user, content: "shared question"]])

    for role <- [:viewer, :editor, :admin, :owner] do
      {_other, conn} = member(project, role)

      listed = list(conn, project, wf)
      assert listed.status == 200, listed.resp_body
      assert session.id in Enum.map(resources(listed), & &1["id"])

      read = get(conn, "/api/ai_sessions/#{session.id}")
      assert read.status == 200, read.resp_body
      assert [%{"content" => "shared question"}] = resource(read)["messages"]
    end
  end

  @tag story: "AI-05", story_line: "cross:role.none"
  test "AI-05 cross:role.none a caller who isn't a collaborator can neither list nor read the project's conversations",
       %{project: project, viewer: viewer, workflow: wf} do
    session = workflow_session(project, wf, viewer, [[role: :user, content: "private"]])
    stranger = session(insert(:user))

    stranger |> list(project, wf) |> Helpers.assert_problem(403, :forbidden)
    stranger |> get("/api/ai_sessions/#{session.id}") |> Helpers.assert_problem(403, :forbidden)
  end

  @tag story: "AI-05", story_line: "cross:auth.mfa_missing"
  test "AI-05 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden" do
    {project, user, conn} = mfa_project(:viewer)
    wf = workflow(project)
    session = workflow_session(project, wf, user, [[role: :user, content: "mine"]])

    conn |> list(project, wf) |> Helpers.assert_problem(403, :forbidden)
    conn |> get("/api/ai_sessions/#{session.id}") |> Helpers.assert_problem(403, :forbidden)
  end

  @tag story: "AI-05", story_line: "cross:project.scheduled_for_deletion"
  test "AI-05 cross:project.scheduled_for_deletion listing a project scheduled for deletion answers 409 scheduled_for_deletion" do
    {project, user, conn} = doomed_project(:viewer)
    wf = workflow(project)
    session = workflow_session(project, wf, user, [[role: :user, content: "mine"]])

    conn |> list(project, wf) |> Helpers.assert_problem(409, :scheduled_for_deletion)

    read = get(conn, "/api/ai_sessions/#{session.id}")
    assert read.status in [403, 404, 409], read.resp_body
    assert body(read)["code"] in ["forbidden", "not_found", "scheduled_for_deletion"]
  end

  @tag story: "AI-05", story_line: "cross:auth.missing_grant"
  test "AI-05 cross:auth.missing_grant a personal access token or service account token can't list or read conversations",
       %{project: project, viewer: viewer, workflow: wf} do
    session = workflow_session(project, wf, viewer, [[role: :user, content: "mine"]])

    for conn <- [pat(viewer), service_account(["projects:write"])] do
      conn |> list(project, wf) |> assert_token_refused()
      conn |> get("/api/ai_sessions/#{session.id}") |> assert_token_refused()
    end
  end
end
