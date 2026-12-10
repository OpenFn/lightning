defmodule LightningWeb.API.V3.AiSessions.ApplyingAndRefusalsTest do
  @moduledoc """
  Applying the code the assistant suggests and reverting it (AI-03), and who
  may reach the AI assistant's routes at all.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers

  alias Lightning.Repo

  setup :stub_usage_limiter_ok

  setup do
    Lightning.AiAssistantHelpers.stub_online()

    project = insert(:project)
    workflow = insert(:simple_workflow, project: project)
    job = hd(Repo.preload(workflow, :jobs).jobs)
    editor = insert(:user)
    viewer = insert(:user)
    insert(:project_user, project: project, user: editor, role: :editor)
    insert(:project_user, project: project, user: viewer, role: :viewer)

    session = insert(:job_chat_session, job: job, project: project, user: viewer)

    suggestion =
      insert(:assistant_chat_message,
        chat_session: session,
        code: "fn(state => ({ ...state, fixed: true }))"
      )

    %{
      project: project,
      workflow: workflow,
      job: job,
      editor: editor,
      viewer: viewer,
      session: session,
      suggestion: suggestion
    }
  end

  defp application_path(session, message),
    do: ~p"/api/v3/ai_sessions/#{session.id}/messages/#{message.id}/application"

  describe "applying suggested code" do
    test "an editor applies it, and the job's code changes",
         %{editor: editor, session: session, suggestion: suggestion, job: job} do
      original = job.body

      conn =
        build_conn()
        |> session_conn(editor)
        |> post(application_path(session, suggestion))

      assert %{
               "data" => %{
                 "id" => id,
                 "attributes" => %{"application" => application}
               }
             } = json_response(conn, 201)

      assert id == suggestion.id
      assert %{"applied_by" => applied_by, "reverted_at" => nil} = application
      assert applied_by == editor.id
      assert Repo.reload(job).body == suggestion.code
      refute Repo.reload(job).body == original
    end

    test "applying again is refused", %{editor: editor} = context do
      conn = session_conn(build_conn(), editor)
      post(conn, application_path(context.session, context.suggestion))

      conn =
        build_conn()
        |> session_conn(editor)
        |> post(application_path(context.session, context.suggestion))

      assert %{"errors" => [%{"path" => "message_id", "code" => "unchanged"}]} =
               json_response(conn, 422)
    end

    test "an editor reverts it, and the job's code is as it was",
         %{editor: editor, session: session, suggestion: suggestion, job: job} do
      original = job.body

      post(
        session_conn(build_conn(), editor),
        application_path(session, suggestion)
      )

      conn =
        build_conn()
        |> session_conn(editor)
        |> delete(application_path(session, suggestion))

      assert %{
               "attributes" => %{
                 "application" => %{"reverted_at" => reverted_at}
               }
             } =
               json_response(conn, 200)["data"]

      refute is_nil(reverted_at)
      assert Repo.reload(job).body == original
    end

    test "a revert after the job changed again is refused",
         %{editor: editor, session: session, suggestion: suggestion, job: job} do
      post(
        session_conn(build_conn(), editor),
        application_path(session, suggestion)
      )

      job
      |> Repo.reload()
      |> Ecto.Changeset.change(body: "fn(s => s)")
      |> Repo.update!()

      conn =
        build_conn()
        |> session_conn(editor)
        |> delete(application_path(session, suggestion))

      assert json_response(conn, 409)["code"] == "concurrent_edit"
      assert Repo.reload(job).body == "fn(s => s)"
    end

    test "reverting code never applied is refused",
         %{editor: editor, session: session, suggestion: suggestion} do
      conn =
        build_conn()
        |> session_conn(editor)
        |> delete(application_path(session, suggestion))

      assert %{"errors" => [%{"path" => "message_id", "code" => "not_allowed"}]} =
               json_response(conn, 422)
    end

    test "a message with no code, or a workflow chat, has nothing to apply",
         %{
           editor: editor,
           session: session,
           project: project,
           workflow: workflow
         } do
      plain = insert(:assistant_chat_message, chat_session: session, code: nil)

      workflow_session =
        insert(:workflow_chat_session, project: project, workflow: workflow)

      yaml =
        insert(:assistant_chat_message,
          chat_session: workflow_session,
          code: "name: x"
        )

      for {s, m} <- [{session, plain}, {workflow_session, yaml}] do
        conn =
          build_conn() |> session_conn(editor) |> post(application_path(s, m))

        assert %{
                 "errors" => [
                   %{"path" => "message_id", "code" => "not_supported"}
                 ]
               } =
                 json_response(conn, 422)
      end
    end

    test "a workflow open in the editor answers 409 being_edited",
         %{
           editor: editor,
           session: session,
           suggestion: suggestion,
           workflow: workflow,
           job: job
         } do
      Lightning.Workflows.Presence.track_user_presence(
        insert(:user),
        workflow.id,
        self()
      )

      conn =
        build_conn()
        |> session_conn(editor)
        |> post(application_path(session, suggestion))

      assert json_response(conn, 409)["code"] == "being_edited"
      refute Repo.reload(job).body == suggestion.code
    end
  end

  describe "who may reach it" do
    test "a viewer may not apply; the 403 doesn't depend on the ids",
         %{viewer: viewer, session: session, suggestion: suggestion} do
      for path <- [
            application_path(session, suggestion),
            ~p"/api/v3/ai_sessions/#{Ecto.UUID.generate()}/messages/#{suggestion.id}/application",
            ~p"/api/v3/ai_sessions/nope/messages/#{suggestion.id}/application"
          ] do
        conn = build_conn() |> session_conn(viewer) |> post(path)
        assert json_response(conn, 403)["code"] == "forbidden", path
      end
    end

    test "someone outside the project is refused alike, whether or not the chat exists",
         %{project: project, session: session} do
      outsider = insert(:user)

      for path <- [
            ~p"/api/v3/ai_sessions/#{session.id}",
            ~p"/api/v3/ai_sessions/#{Ecto.UUID.generate()}",
            ~p"/api/v3/ai_sessions/nope",
            ~p"/api/v3/projects/#{project}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}",
            ~p"/api/v3/projects/#{Ecto.UUID.generate()}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}"
          ] do
        conn = build_conn() |> session_conn(outsider) |> get(path)
        assert json_response(conn, 403)["code"] == "forbidden", path
      end
    end

    test "a member hears 403, not 404, for an unknown chat at the top level",
         %{viewer: viewer} do
      conn =
        build_conn()
        |> session_conn(viewer)
        |> get(~p"/api/v3/ai_sessions/#{Ecto.UUID.generate()}")

      assert json_response(conn, 403)["code"] == "forbidden"
    end

    test "a project member without MFA, where the project requires it, is refused",
         %{project: project, viewer: viewer, session: session} do
      project |> Ecto.Changeset.change(requires_mfa: true) |> Repo.update!()

      conn =
        build_conn()
        |> session_conn(viewer)
        |> get(~p"/api/v3/ai_sessions/#{session.id}")

      assert json_response(conn, 403)["code"] == "forbidden"
    end

    test "a project scheduled for deletion answers 409",
         %{project: project, viewer: viewer, session: session} do
      project
      |> Ecto.Changeset.change(
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      conn =
        build_conn()
        |> session_conn(viewer)
        |> get(~p"/api/v3/ai_sessions/#{session.id}")

      assert json_response(conn, 409)["code"] == "scheduled_for_deletion"
    end

    test "a personal access token is refused, whatever its grants",
         %{viewer: viewer, session: session} do
      token = Lightning.Accounts.generate_api_token(viewer)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> get(~p"/api/v3/ai_sessions/#{session.id}")

      assert json_response(conn, 403)["code"] == "forbidden"
    end

    test "an instance without the assistant answers 501", %{
      viewer: viewer,
      session: session
    } do
      Mox.stub(Lightning.MockConfig, :apollo, fn _key -> nil end)

      conn =
        build_conn()
        |> session_conn(viewer)
        |> get(~p"/api/v3/ai_sessions/#{session.id}")

      assert json_response(conn, 501)["code"] == "not_implemented"
    end
  end
end
