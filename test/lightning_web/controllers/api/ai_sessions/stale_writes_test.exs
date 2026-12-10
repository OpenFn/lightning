defmodule LightningWeb.API.AiSessions.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Repo

  setup :assistant_on

  setup %{conn: conn} do
    %{conn: conn, project: project, user: user} = member(conn, :editor)
    workflow = insert(:simple_workflow, project: project)
    [job] = workflow.jobs
    job = job |> Ecto.Changeset.change(body: "before") |> Repo.update!()

    session =
      insert(:chat_session,
        user: user,
        session_type: "job_code",
        job: job,
        project: project
      )

    reply =
      insert(:chat_message,
        chat_session: session,
        user: nil,
        role: :assistant,
        code: "suggested"
      )

    %{
      conn: conn,
      project: project,
      user: user,
      job: job,
      session: session,
      reply: reply
    }
  end

  test "a project deleted while a session starts answers 409 and starts nothing",
       %{conn: conn, project: project} do
    delete_project_mid_save(project.id)

    conn
    |> post(~p"/api/projects/#{project.id}/ai_sessions", %{
      "kind" => "workflow",
      "content" => "Hi"
    })
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.get(Lightning.Projects.Project, project.id)
  end

  test "a session deleted while a message is sent answers 409 and sends nothing",
       %{conn: conn, session: session, job: job} do
    # The send reads the session's job after the session, and before it
    # writes the message.
    after_first_query("jobs", job.id, fn _id ->
      Repo.query!("DELETE FROM ai_chat_messages WHERE chat_session_id = $1", [
        Ecto.UUID.dump!(session.id)
      ])

      Repo.query!("DELETE FROM ai_chat_sessions WHERE id = $1", [
        Ecto.UUID.dump!(session.id)
      ])
    end)

    conn
    |> post(~p"/api/ai_sessions/#{session.id}/messages", %{"content" => "Hi"})
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.get(ChatSession, session.id)
    refute Repo.exists?(ChatMessage)
  end

  test "a message deleted while it is retried answers 409", %{
    conn: conn,
    session: session,
    user: user
  } do
    failed =
      insert(:chat_message,
        chat_session: session,
        user: user,
        role: :user,
        status: :error
      )

    after_first_query("ai_chat_messages", failed.id, fn id ->
      Repo.query!("DELETE FROM ai_chat_messages WHERE id = $1", [id])
    end)

    conn
    |> post(~p"/api/ai_sessions/#{session.id}/messages/#{failed.id}/retries")
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.get(ChatMessage, failed.id)
  end

  test "a job changed while a suggestion is applied keeps the other change",
       %{conn: conn, session: session, reply: reply, job: job} do
    after_first_query("jobs", job.id, fn id ->
      Repo.query!("UPDATE jobs SET body = 'theirs' WHERE id = $1", [id])
    end)

    conn
    |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
    |> assert_problem(409, :concurrent_edit, [])

    assert Repo.reload!(job).body == "theirs"
    refute Map.has_key?(Repo.reload!(reply).meta, "application")
  end

  test "a workflow saved while a suggestion is applied keeps the other save",
       %{conn: conn, session: session, reply: reply, job: job} do
    bump_workflow_lock_mid_save(job.workflow_id)

    conn
    |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
    |> assert_problem(409, :concurrent_edit, [])

    assert Repo.reload!(job).body == "before"
  end

  test "a job changed while a suggestion is reverted keeps the other change",
       %{conn: conn, session: session, reply: reply, job: job} do
    conn
    |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
    |> json_response(201)

    after_first_query("jobs", job.id, fn id ->
      Repo.query!("UPDATE jobs SET body = 'theirs' WHERE id = $1", [id])
    end)

    conn
    |> delete(
      ~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application"
    )
    |> assert_problem(409, :concurrent_edit, [])

    assert Repo.reload!(job).body == "theirs"
  end
end
