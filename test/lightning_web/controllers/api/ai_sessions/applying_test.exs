defmodule LightningWeb.API.AiSessions.ApplyingTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.AppliedChange
  alias Lightning.Repo
  alias Lightning.Workflows.Events.WorkflowUpdated
  alias Lightning.Workflows.Job

  setup :assistant_on

  defp suggestion(context, code \\ "fn(state => ({ ...state, mapped: true }))") do
    %{project: project, job: job, user: user} = context

    session =
      insert(:chat_session,
        session_type: "job_code",
        job: job,
        project: project,
        user: user
      )

    message =
      insert(:chat_message,
        chat_session: session,
        user: nil,
        role: :assistant,
        status: :success,
        content: "Try this",
        code: code
      )

    %{session: session, message: message}
  end

  describe "applying a suggestion" do
    test "an editor applies the code to the job, and collaborators hear of it",
         %{conn: conn} do
      context = member_with_session(conn, :editor)
      %{session: session, message: message} = suggestion(context)
      Lightning.Workflows.Events.subscribe(context.project.id)

      conn =
        post(
          context.conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{message.id}/applied_changes"
        )

      body = json_response(conn, 201)
      change = Repo.get!(AppliedChange, body["data"]["id"])

      assert body["data"]["attributes"] == %{
               "message_id" => message.id,
               "job_id" => context.job.id,
               "workflow_id" => nil,
               "created_workflow" => false,
               "previous_body" => "fn(state => state)",
               "applied_body" => "fn(state => ({ ...state, mapped: true }))",
               "reverted_at" => nil,
               "inserted_at" => DateTime.to_iso8601(change.inserted_at)
             }

      assert Repo.get!(Job, context.job.id).body ==
               "fn(state => ({ ...state, mapped: true }))"

      workflow_id = context.workflow.id
      assert_received %WorkflowUpdated{workflow: %{id: ^workflow_id}}
    end

    test "a viewer may not apply", %{conn: conn} do
      context = member_with_session(conn, :viewer)
      %{session: session, message: message} = suggestion(context)

      conn =
        post(
          context.conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{message.id}/applied_changes"
        )

      assert_problem(conn, 403, :forbidden, [])
      assert Repo.get!(Job, context.job.id).body == "fn(state => state)"
    end

    test "a message without code has nothing to apply", %{conn: conn} do
      context = member_with_session(conn, :editor)
      %{session: session} = suggestion(context)

      question =
        insert(:chat_message,
          chat_session: session,
          role: :user,
          user: context.user,
          status: :success
        )

      conn =
        post(
          context.conn,
          ~p"/api/ai_sessions/#{session.id}/messages/#{question.id}/applied_changes"
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "message_id",
          "code" => "not_supported",
          "detail" => "has no code to apply"
        }
      ])
    end
  end

  describe "reverting an applied suggestion" do
    setup %{conn: conn} do
      context = member_with_session(conn, :editor)
      %{session: session, message: message} = suggestion(context)

      post(
        context.conn,
        ~p"/api/ai_sessions/#{session.id}/messages/#{message.id}/applied_changes"
      )

      change = Repo.get_by!(AppliedChange, chat_message_id: message.id)
      Map.merge(context, %{session: session, change: change})
    end

    test "puts the job's code back", %{conn: conn, session: session} = context do
      conn =
        delete(
          conn,
          ~p"/api/ai_sessions/#{session.id}/applied_changes/#{context.change.id}"
        )

      assert %{"reverted_at" => reverted_at} =
               json_response(conn, 200)["data"]["attributes"]

      refute is_nil(reverted_at)
      assert Repo.get!(Job, context.job.id).body == "fn(state => state)"
    end

    test "a change reverted already is refused", %{conn: conn} = context do
      path =
        ~p"/api/ai_sessions/#{context.session.id}/applied_changes/#{context.change.id}"

      delete(conn, path)
      conn = delete(conn, path)

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "applied_change_id",
          "code" => "unchanged",
          "detail" => "has already been reverted"
        }
      ])
    end

    test "stale writes: the job changed since, so the revert is refused",
         %{conn: conn} = context do
      context.job
      |> Ecto.Changeset.change(body: "fn(state => 'edited by hand')")
      |> Repo.update!()

      conn =
        delete(
          conn,
          ~p"/api/ai_sessions/#{context.session.id}/applied_changes/#{context.change.id}"
        )

      assert_problem(conn, 409, :concurrent_edit, [])

      assert Repo.get!(Job, context.job.id).body ==
               "fn(state => 'edited by hand')"
    end
  end
end
