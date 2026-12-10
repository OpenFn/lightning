defmodule LightningWeb.API.AiSessions.ApplyingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.CollaborationHelpers
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.Collaborate
  alias Lightning.Collaboration.Session
  alias Lightning.Repo
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Workflow

  setup :assistant_on

  setup %{conn: conn} do
    %{conn: conn, project: project, user: user} = member(conn, :editor)
    workflow = insert(:simple_workflow, project: project)
    [job] = workflow.jobs

    job =
      job |> Ecto.Changeset.change(body: "fn(state => state)") |> Repo.update!()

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
        content: "Try this",
        code: "fn(state => ({ ...state, fixed: true }))"
      )

    %{
      conn: conn,
      project: project,
      user: user,
      workflow: Repo.reload!(workflow),
      job: job,
      session: session,
      reply: reply
    }
  end

  describe "applying a suggestion" do
    test "an editor writes the reply's code onto the job, as a new version of the workflow",
         %{
           conn: conn,
           session: session,
           reply: reply,
           job: job,
           workflow: workflow,
           user: user
         } do
      conn =
        put(
          conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application"
        )

      reply = Repo.reload!(reply)
      applied_at = reply.meta["application"]["applied_at"]

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "ai_messages",
                 "id" => reply.id,
                 "attributes" => %{
                   "role" => "assistant",
                   "content" => "Try this",
                   "code" => "fn(state => ({ ...state, fixed: true }))",
                   "status" => "success",
                   "applied" => %{"job_id" => job.id, "applied_at" => applied_at},
                   "inserted_at" => json_time(reply.inserted_at)
                 }
               }
             }

      assert Repo.reload!(job).body == "fn(state => ({ ...state, fixed: true }))"
      assert Repo.reload!(workflow).lock_version == workflow.lock_version + 1
      assert reply.meta["application"]["previous_body"] == "fn(state => state)"
      assert reply.meta["application"]["applied_by"] == user.id
    end

    test "collaborators with the workflow open see the change as it is applied",
         %{
           conn: conn,
           session: session,
           reply: reply,
           job: job,
           workflow: workflow,
           user: user
         } do
      {:ok, _doc} =
        start_collaboration_document(workflow, "workflow:#{workflow.id}")

      {:ok, session_pid} = Collaborate.start(workflow: workflow, user: user)
      allow_collaboration_process(session_pid)

      on_exit(fn ->
        if Process.alive?(session_pid) do
          try do
            Session.stop(session_pid)
          catch
            :exit, _ -> :ok
          end
        end

        ensure_doc_supervisor_stopped(workflow.id)
      end)

      conn
      |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
      |> json_response(201)

      doc = Session.get_doc(session_pid)

      body =
        doc
        |> Yex.Doc.get_array("jobs")
        |> Enum.map(&Yex.Map.to_map/1)
        |> Enum.find(&(&1["id"] == job.id))
        |> Map.fetch!("body")

      assert to_string(body) == "fn(state => ({ ...state, fixed: true }))"
    end

    test "applying a reply the job already holds changes nothing", %{
      conn: conn,
      session: session,
      reply: reply,
      workflow: workflow
    } do
      conn
      |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
      |> json_response(201)

      conn
      |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
      |> json_response(200)

      assert Repo.reload!(workflow).lock_version == workflow.lock_version + 1
    end

    test "only an assistant's reply with code, in a session about a saved job, can be applied",
         %{conn: conn, session: session, user: user, project: project} do
      question =
        insert(:chat_message, chat_session: session, user: user, role: :user)

      conn
      |> put(
        ~p"/api/ai_sessions/#{session.id}/messages/#{question.id}/application"
      )
      |> assert_problem(422, :invalid, [
        %{
          "path" => "message_id",
          "code" => "not_allowed",
          "detail" => "has no suggested code"
        }
      ])

      workflow_session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project
        )

      workflow_reply =
        insert(:chat_message,
          chat_session: workflow_session,
          user: nil,
          role: :assistant,
          code: "workflow: yaml"
        )

      conn
      |> put(
        ~p"/api/ai_sessions/#{workflow_session.id}/messages/#{workflow_reply.id}/application"
      )
      |> assert_problem(422, :invalid, [
        %{
          "path" => "id",
          "code" => "not_supported",
          "detail" => "is not about a saved job"
        }
      ])
    end
  end

  describe "reverting a suggestion" do
    test "an editor puts back the job's code from before the reply was applied",
         %{
           conn: conn,
           session: session,
           reply: reply,
           job: job
         } do
      conn
      |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
      |> json_response(201)

      conn =
        delete(
          conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application"
        )

      assert response(conn, 204) == ""
      assert Repo.reload!(job).body == "fn(state => state)"
      refute Map.has_key?(Repo.reload!(reply).meta, "application")
    end

    test "a job changed since the reply was applied keeps the newer code", %{
      conn: conn,
      session: session,
      reply: reply,
      job: job
    } do
      conn
      |> put(~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application")
      |> json_response(201)

      job
      |> Repo.reload!()
      |> Ecto.Changeset.change(body: "fn(s => s)")
      |> Repo.update!()

      conn
      |> delete(
        ~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application"
      )
      |> assert_problem(409, :concurrent_edit, [])

      assert Repo.reload!(job).body == "fn(s => s)"
    end

    test "a reply never applied has nothing to revert", %{
      conn: conn,
      session: session,
      reply: reply
    } do
      conn
      |> delete(
        ~p"/api/ai_sessions/#{session.id}/messages/#{reply.id}/application"
      )
      |> assert_problem(404, :not_found, [])
    end
  end

  test "a viewer may not apply or revert, whether or not the message exists", %{
    session: session,
    reply: reply,
    project: project,
    job: job
  } do
    %{conn: viewer} = join(build_conn(), project, :viewer)

    for message_id <- [reply.id, Ecto.UUID.generate(), "not-a-uuid"],
        method <- [:put, :delete] do
      viewer
      |> dispatch(
        @endpoint,
        method,
        "/api/ai_sessions/#{session.id}/messages/#{message_id}/application"
      )
      |> assert_problem(403, :forbidden, [])
    end

    assert Repo.get!(Job, job.id).body == "fn(state => state)"
    refute Map.has_key?(Repo.get!(ChatMessage, reply.id).meta, "application")
    assert Repo.get!(Workflow, job.workflow_id)
  end
end
