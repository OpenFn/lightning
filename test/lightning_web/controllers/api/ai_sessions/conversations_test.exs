defmodule LightningWeb.API.AiSessions.ConversationsTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.Repo

  setup :assistant_on

  defp workflow_session(project, workflow, author, title \\ "Plan the intake") do
    insert(:chat_session,
      session_type: "workflow_template",
      project: project,
      workflow: workflow,
      user: author,
      title: title
    )
  end

  describe "returning to earlier conversations" do
    test "every collaborator reads a session another member started", %{
      conn: conn
    } do
      %{conn: conn, project: project, workflow: workflow} =
        member_with_session(conn, :viewer)

      author = insert(:user)
      insert(:project_user, project: project, user: author, role: :editor)
      session = workflow_session(project, workflow, author)

      question =
        insert(:chat_message,
          chat_session: session,
          user: author,
          role: :user,
          content: "Add a step",
          status: :success
        )

      answer =
        insert(:chat_message,
          chat_session: session,
          user: nil,
          role: :assistant,
          content: "Here it is",
          code: "jobs: {}",
          status: :success
        )

      conn = get(conn, ~p"/api/ai_sessions/#{session.id}")

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "ai_sessions",
                 "id" => session.id,
                 "attributes" => %{
                   "title" => "Plan the intake",
                   "kind" => "workflow",
                   "job_id" => nil,
                   "workflow_id" => workflow.id,
                   "message_count" => 2,
                   "messages" => [
                     %{
                       "id" => question.id,
                       "role" => "user",
                       "content" => "Add a step",
                       "code" => nil,
                       "status" => "success",
                       "inserted_at" => iso(question.inserted_at)
                     },
                     %{
                       "id" => answer.id,
                       "role" => "assistant",
                       "content" => "Here it is",
                       "code" => "jobs: {}",
                       "status" => "success",
                       "inserted_at" => iso(answer.inserted_at)
                     }
                   ],
                   "inserted_at" => iso(session.inserted_at),
                   "updated_at" => iso(session.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{
                   "self" =>
                     LightningWeb.Endpoint.url() <>
                       "/api/ai_sessions/#{session.id}"
                 }
               }
             }
    end

    test "lists a workflow's sessions from every author, newest first", %{
      conn: conn
    } do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :viewer)

      other = insert(:user)
      older = workflow_session(project, workflow, other, "Older")
      newer = workflow_session(project, workflow, user, "Newer")

      Repo.update_all(
        from(s in Lightning.AiAssistant.ChatSession, where: s.id == ^older.id),
        set: [updated_at: ~U[2026-01-01 00:00:00Z]]
      )

      _elsewhere =
        workflow_session(project, insert(:workflow, project: project), user)

      conn =
        get(
          conn,
          ~p"/api/projects/#{project.id}/ai_sessions?workflow_id=#{workflow.id}"
        )

      body = json_response(conn, 200)

      assert Enum.map(body["data"], & &1["id"]) == [newer.id, older.id]
      refute Map.has_key?(hd(body["data"])["attributes"], "messages")

      assert body["meta"] == %{
               "page_number" => 1,
               "page_size" => 10,
               "total_entries" => 2,
               "total_pages" => 1
             }
    end

    test "a list needs a job or a workflow", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :viewer)

      conn = get(conn, ~p"/api/projects/#{project.id}/ai_sessions?job_id=nope")

      assert_problem(conn, 400, :invalid_parameter, [
        %{"parameter" => "job_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end
  end

  describe "sending a message" do
    test "a viewer sends one about the job in the editor", %{conn: conn} do
      %{conn: conn, project: project, job: job, user: user} =
        member_with_session(conn, :viewer)

      session =
        insert(:chat_session,
          session_type: "job_code",
          job: job,
          project: project,
          user: user
        )

      conn =
        post(conn, ~p"/api/ai_sessions/#{session.id}/messages", %{
          "content" => "Explain line 3",
          "context" => %{
            "body" => "fn(s => s)",
            "adaptor" => "@openfn/language-http@latest"
          }
        })

      assert %{
               "type" => "ai_messages",
               "id" => id,
               "attributes" => %{"role" => "user", "content" => "Explain line 3"}
             } = json_response(conn, 201)["data"]

      assert Repo.get!(ChatMessage, id).chat_session_id == session.id

      assert Repo.reload!(session).meta["runtime_context"]["job_adaptor"] ==
               "@openfn/language-http@latest"
    end

    test "an empty or overlong message is refused", %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :viewer)

      session = workflow_session(project, workflow, user)

      for {content, entry} <- [
            {"  ", %{"code" => "required", "detail" => "can't be blank"}},
            {String.duplicate("a", 10_001),
             %{
               "code" => "too_long",
               "detail" => "should be at most 10000 character(s)"
             }}
          ] do
        conn =
          post(conn, ~p"/api/ai_sessions/#{session.id}/messages", %{
            "content" => content
          })

        assert_problem(conn, 422, :invalid, [
          Map.put(entry, "pointer", "#/content")
        ])
      end
    end
  end

  describe "retrying a failed message" do
    setup %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :viewer)

      session = workflow_session(project, workflow, insert(:user))
      %{conn: conn, session: session, user: user}
    end

    test "a viewer asks again", %{conn: conn, session: session, user: user} do
      failed =
        insert(:chat_message,
          chat_session: session,
          user: user,
          role: :user,
          status: :error,
          content: "Build it"
        )

      conn =
        post(
          conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{failed.id}/retries"
        )

      assert %{"id" => id, "attributes" => %{"content" => "Build it"}} =
               json_response(conn, 201)["data"]

      assert id == failed.id
    end

    test "only a failed message can be retried", %{
      conn: conn,
      session: session,
      user: user
    } do
      done =
        insert(:chat_message,
          chat_session: session,
          user: user,
          role: :user,
          status: :success
        )

      conn =
        post(
          conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{done.id}/retries"
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "message_id",
          "code" => "not_allowed",
          "detail" => "has not failed"
        }
      ])
    end

    test "a message from another session is not found", %{
      conn: conn,
      session: session
    } do
      stranger = insert(:chat_message, role: :user, status: :error)

      conn =
        post(
          conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{stranger.id}/retries"
        )

      assert_problem(conn, 404, :not_found, [])
    end
  end
end
