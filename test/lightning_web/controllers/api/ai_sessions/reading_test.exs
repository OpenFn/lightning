defmodule LightningWeb.API.AiSessions.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias LightningWeb.API.SessionHelpers

  setup :assistant_on

  describe "listing a project's sessions" do
    test "a viewer lists the sessions every collaborator started about a workflow, newest first",
         %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)
      workflow = insert(:workflow, project: project)
      %{user: editor} = join(build_conn(), project, :editor)
      %{user: owner} = join(build_conn(), project, :owner)

      older =
        insert(:chat_session,
          user: editor,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          title: "Older",
          updated_at: ~U[2026-01-01 00:00:00Z]
        )

      insert(:chat_message, chat_session: older, user: editor)
      insert(:chat_message, chat_session: older, user: editor)

      newer =
        insert(:chat_session,
          user: owner,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          title: "Newer",
          updated_at: ~U[2026-02-01 00:00:00Z]
        )

      # Neither about this workflow, nor in this project.
      insert(:chat_session, session_type: "workflow_template", project: project)

      insert(:chat_session,
        session_type: "workflow_template",
        project: insert(:project),
        workflow: insert(:workflow)
      )

      conn =
        get(
          conn,
          ~p"/api/projects/#{project.id}/ai_sessions?workflow_id=#{workflow.id}"
        )

      base =
        LightningWeb.Endpoint.url() <> "/api/projects/#{project.id}/ai_sessions"

      page = "?page=1&page_size=10&workflow_id=#{workflow.id}"

      assert json_response(conn, 200) == %{
               "data" => [
                 listed(newer, "Newer", 0),
                 listed(older, "Older", 2)
               ],
               "meta" => %{
                 "total_entries" => 2,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => %{
                 "self" => base <> page,
                 "first" => base <> page,
                 "last" => base <> page,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "sessions about a job list by the job", %{conn: conn} do
      %{conn: conn, project: project, user: user} = member(conn, :viewer)
      job = insert(:job, workflow: insert(:workflow, project: project))

      session =
        insert(:chat_session,
          user: user,
          session_type: "job_code",
          job: job,
          title: "About the job"
        )

      insert(:chat_session,
        user: user,
        session_type: "job_code",
        job: insert(:job)
      )

      conn =
        get(conn, ~p"/api/projects/#{project.id}/ai_sessions?job_id=#{job.id}")

      assert [%{"id" => id, "attributes" => %{"kind" => "job_code"}}] =
               json_response(conn, 200)["data"]

      assert id == session.id
    end

    test "pages with page and page_size", %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)
      workflow = insert(:workflow, project: project)

      insert_list(3, :chat_session,
        session_type: "workflow_template",
        project: project,
        workflow: workflow
      )

      conn =
        get(
          conn,
          ~p"/api/projects/#{project.id}/ai_sessions?workflow_id=#{workflow.id}&page=2&page_size=2"
        )

      body = json_response(conn, 200)
      assert length(body["data"]) == 1
      assert body["meta"]["page_number"] == 2
      assert body["meta"]["total_pages"] == 2
    end

    test "a list needs exactly one of job_id or workflow_id, each a UUID", %{
      conn: conn
    } do
      %{conn: conn, project: project} = member(conn, :viewer)
      id = Ecto.UUID.generate()

      for {query, entries} <- [
            {"",
             [
               %{
                 "parameter" => "job_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {"?job_id=#{id}&workflow_id=#{id}",
             [
               %{
                 "parameter" => "workflow_id",
                 "code" => "exclusive",
                 "detail" => "can't be sent with job_id"
               }
             ]},
            {"?job_id=nope",
             [
               %{
                 "parameter" => "job_id",
                 "code" => "type",
                 "detail" => "is invalid"
               }
             ]}
          ] do
        conn
        |> get("/api/projects/#{project.id}/ai_sessions" <> query)
        |> assert_problem(400, :invalid_parameter, entries)
      end
    end
  end

  describe "reading a session" do
    test "a collaborator returns to a conversation someone else started, messages oldest first",
         %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)
      %{user: editor} = join(build_conn(), project, :editor)

      session =
        insert(:chat_session,
          user: editor,
          session_type: "workflow_template",
          project: project,
          title: "Design a pipeline"
        )

      question =
        insert(:chat_message,
          chat_session: session,
          user: editor,
          role: :user,
          content: "Build it",
          inserted_at: ~U[2026-01-01 00:00:00Z]
        )

      answer =
        insert(:chat_message,
          chat_session: session,
          user: nil,
          role: :assistant,
          content: "Here it is",
          code: "workflow: yaml",
          inserted_at: ~U[2026-01-01 00:01:00Z]
        )

      insert(:chat_message,
        chat_session: session,
        user: editor,
        status: :cancelled
      )

      conn = get(conn, ~p"/api/ai_sessions/#{session.id}")

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "ai_sessions",
                 "id" => session.id,
                 "attributes" => %{
                   "title" => "Design a pipeline",
                   "kind" => "workflow",
                   "job_id" => nil,
                   "workflow_id" => nil,
                   "message_count" => 2,
                   "messages" => [
                     %{
                       "id" => question.id,
                       "role" => "user",
                       "content" => "Build it",
                       "code" => nil,
                       "status" => "success",
                       "applied" => nil,
                       "inserted_at" => "2026-01-01T00:00:00Z"
                     },
                     %{
                       "id" => answer.id,
                       "role" => "assistant",
                       "content" => "Here it is",
                       "code" => "workflow: yaml",
                       "status" => "success",
                       "applied" => nil,
                       "inserted_at" => "2026-01-01T00:01:00Z"
                     }
                   ],
                   "inserted_at" => json_time(session.inserted_at),
                   "updated_at" => json_time(session.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{"self" => session_url(session)}
               },
               "links" => %{"self" => session_url(session)}
             }
    end

    test "a support user may read a project that allows support access", %{
      conn: conn
    } do
      support = insert(:user, support_user: true)
      project = insert(:project, allow_support_access: true)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project
        )

      conn
      |> SessionHelpers.session_conn(support)
      |> get(~p"/api/ai_sessions/#{session.id}")
      |> json_response(200)

      conn
      |> SessionHelpers.session_conn(support)
      |> post(~p"/api/ai_sessions/#{session.id}/messages", %{"content" => "Hi"})
      |> assert_problem(403, :forbidden, [])
    end
  end

  defp listed(session, title, count) do
    %{
      "type" => "ai_sessions",
      "id" => session.id,
      "attributes" => %{
        "title" => title,
        "kind" => "workflow",
        "job_id" => nil,
        "workflow_id" => session.workflow_id,
        "message_count" => count,
        "inserted_at" => json_time(session.inserted_at),
        "updated_at" => json_time(session.updated_at)
      },
      "relationships" => %{},
      "links" => %{"self" => session_url(session)}
    }
  end
end
