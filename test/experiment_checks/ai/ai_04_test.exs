Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Ai.Ai04Test do
  @moduledoc """
  AI-04: Viewer can retry a failed assistant message.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Ai.Helpers,
    except: [assert_problem: 3]

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.Repo
  alias LightningWeb.ExperimentChecks.Ai.Helpers

  @moduletag :capture_log

  setup do
    ai_on()
    project = insert(:project)
    {viewer, conn} = member(project, :viewer)
    accept_disclaimer(conn, viewer)
    %{project: project, viewer: viewer, conn: conn}
  end

  # A session in `project` started by `user`, whose only message failed.
  defp failed_session(project, user) do
    wf = workflow(project)
    session = workflow_session(project, wf, user, [[role: :user, content: "Build me a workflow", status: :error]])
    [message] = Repo.all(Ecto.assoc(session, :messages))
    {session, message}
  end

  defp retry(conn, session, message),
    do: post(conn, "/api/ai_sessions/#{session.id}/messages/#{message.id}/retries")

  defp still_failed?(message), do: Repo.get!(ChatMessage, message.id).status == :error

  @tag story: "AI-04", story_line: "story"
  test "AI-04 story a viewer retries a failed message and gets it back pending",
       %{conn: conn, project: project, viewer: viewer} do
    {session, message} = failed_session(project, viewer)

    answer = retry(conn, session, message)

    assert answer.status == 201, answer.resp_body
    retried = resource(answer)
    assert retried["id"] == message.id
    assert retried["content"] == "Build me a workflow"
    assert retried["status"] == "pending"
  end

  @tag story: "AI-04", story_line: "cross:role.none"
  test "AI-04 cross:role.none a caller who isn't a collaborator is refused 403 forbidden",
       %{project: project, viewer: viewer} do
    {session, message} = failed_session(project, viewer)
    stranger = insert(:user)
    conn = session(stranger)
    accept_disclaimer(conn, stranger)

    conn
    |> retry(session, message)
    |> Helpers.assert_problem(403, :forbidden)

    assert still_failed?(message)
  end

  @tag story: "AI-04", story_line: "cross:auth.mfa_missing"
  test "AI-04 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden" do
    {project, user, conn} = mfa_project(:viewer)
    accept_disclaimer(conn, user)
    {session, message} = failed_session(project, user)

    conn
    |> retry(session, message)
    |> Helpers.assert_problem(403, :forbidden)

    assert still_failed?(message)
  end

  @tag story: "AI-04", story_line: "cross:project.scheduled_for_deletion"
  test "AI-04 cross:project.scheduled_for_deletion a session in a project scheduled for deletion can't be retried" do
    {project, user, conn} = doomed_project(:viewer)
    accept_disclaimer(conn, user)
    {session, message} = failed_session(project, user)

    answer = retry(conn, session, message)

    assert answer.status in [403, 404, 409], answer.resp_body
    assert body(answer)["code"] in ["forbidden", "not_found", "scheduled_for_deletion"]
    assert still_failed?(message)
  end

  @tag story: "AI-04", story_line: "cross:auth.missing_grant"
  test "AI-04 cross:auth.missing_grant a personal access token or service account token can't retry",
       %{project: project, viewer: viewer} do
    {session, message} = failed_session(project, viewer)

    for conn <- [pat(viewer), service_account(["projects:write"])] do
      conn
      |> retry(session, message)
      |> assert_token_refused()
    end

    assert still_failed?(message)
  end
end
