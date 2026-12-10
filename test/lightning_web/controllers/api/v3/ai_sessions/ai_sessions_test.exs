defmodule LightningWeb.API.V3.AiSessionsTest do
  @moduledoc """
  The AI assistant's chats on `/api/v3`: starting one about a job or a
  workflow (AI-01, AI-02), sending messages with what they attach, retrying a
  failed one (AI-04), and returning to earlier chats (AI-05).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.Repo

  setup :stub_usage_limiter_ok

  setup do
    Lightning.AiAssistantHelpers.stub_online()

    project = insert(:project)
    workflow = insert(:simple_workflow, project: project)
    job = hd(Repo.preload(workflow, :jobs).jobs)
    viewer = insert(:user)
    insert(:project_user, project: project, user: viewer, role: :viewer)

    %{project: project, workflow: workflow, job: job, viewer: viewer}
  end

  defp viewer_conn(%{viewer: viewer}), do: session_conn(build_conn(), viewer)

  defp manual(fun), do: Oban.Testing.with_testing_mode(:manual, fun)

  defp start_body(attributes),
    do: %{"data" => %{"type" => "ai_sessions", "attributes" => attributes}}

  defp message_body(attributes),
    do: %{"data" => %{"type" => "ai_messages", "attributes" => attributes}}

  describe "POST /api/v3/projects/:project_id/ai_sessions" do
    test "a viewer starts a chat about a workflow, its first message pending",
         %{project: project, workflow: workflow} = context do
      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/projects/#{project}/ai_sessions",
            start_body(%{
              "kind" => "workflow",
              "workflow_id" => workflow.id,
              "message" => %{"content" => "Add a step that posts to DHIS2"}
            })
          )
        end)

      assert %{"data" => data} = json_response(conn, 201)

      assert %{
               "type" => "ai_sessions",
               "attributes" => %{
                 "kind" => "workflow",
                 "workflow_id" => workflow_id,
                 "message_count" => 1,
                 "messages" => [
                   %{
                     "role" => "user",
                     "content" => "Add a step that posts to DHIS2",
                     "status" => "pending"
                   }
                 ]
               }
             } = data

      assert workflow_id == workflow.id
      assert [location] = get_resp_header(conn, "location")
      assert location == "/api/v3/ai_sessions/#{data["id"]}"
    end

    test "a viewer starts a chat to design a new workflow", context do
      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/projects/#{context.project}/ai_sessions",
            start_body(%{
              "kind" => "workflow",
              "message" => %{"content" => "Sync patients from CommCare"}
            })
          )
        end)

      assert %{"attributes" => %{"kind" => "workflow", "workflow_id" => nil}} =
               json_response(conn, 201)["data"]
    end

    test "a viewer asks about a job's code, attaching a run's logs and io",
         %{project: project, workflow: workflow, job: job} = context do
      work_order = insert(:workorder, workflow: workflow)

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: hd(Repo.preload(workflow, :triggers).triggers),
          dataclip: build(:dataclip)
        )

      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/projects/#{project}/ai_sessions",
            start_body(%{
              "kind" => "job_code",
              "job_id" => job.id,
              "message" => %{
                "content" => "Why does this fail?",
                "context" => %{"body" => "fn(s => s)", "adaptor" => job.adaptor},
                "attach" => %{
                  "code" => true,
                  "logs" => true,
                  "io" => true,
                  "run_id" => run.id
                }
              }
            })
          )
        end)

      assert %{"attributes" => %{"kind" => "job_code", "job_id" => job_id}} =
               data = json_response(conn, 201)["data"]

      assert job_id == job.id

      session = Lightning.AiAssistant.get_session!(data["id"])

      assert %{
               "follow_run_id" => follow_run_id,
               "message_options" => %{"log" => true, "attach_io_data" => true},
               "runtime_context" => %{"job_body" => "fn(s => s)"}
             } = session.meta

      assert follow_run_id == run.id

      assert [%ChatMessage{meta: %{"request" => %{"attach" => attach}}}] =
               session.messages

      assert attach["run_id"] == run.id
    end

    test "code not asked for is not sent",
         %{project: project, job: job} = context do
      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/projects/#{project}/ai_sessions",
            start_body(%{
              "kind" => "job_code",
              "job_id" => job.id,
              "message" => %{"content" => "What adaptor is this?"}
            })
          )
        end)

      id = json_response(conn, 201)["data"]["id"]
      session = Lightning.AiAssistant.get_session!(id)

      assert %{
               "runtime_context" => %{"job_body" => ""},
               "message_options" => %{"log" => false, "attach_io_data" => false}
             } = session.meta
    end

    test "refuses a bad body with every problem in one 422",
         %{project: project} = context do
      other_job = insert(:job, workflow: insert(:workflow))

      other_run =
        insert(:run,
          work_order: build(:workorder),
          dataclip: build(:dataclip),
          starting_trigger: build(:trigger)
        )

      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/projects/#{project}/ai_sessions",
          start_body(%{
            "kind" => "job_code",
            "job_id" => other_job.id,
            "message" => %{
              "content" => String.duplicate("a", 10_001),
              "attach" => %{"logs" => true, "run_id" => other_run.id}
            }
          })
        )

      assert %{"code" => "invalid", "errors" => errors} =
               json_response(conn, 422)

      assert errors
             |> Enum.map(&{&1["pointer"], &1["code"]})
             |> Enum.sort() == [
               {"#/data/attributes/job_id", "not_found"},
               {"#/data/attributes/message/attach/run_id", "not_found"},
               {"#/data/attributes/message/content", "too_long"}
             ]
    end

    test "refuses an unknown kind and a missing message", context do
      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/projects/#{context.project}/ai_sessions",
          start_body(%{"kind" => "chat"})
        )

      assert %{"errors" => errors} = json_response(conn, 422)

      assert errors |> Enum.map(&{&1["pointer"], &1["code"]}) |> Enum.sort() == [
               {"#/data/attributes/kind", "not_allowed"},
               {"#/data/attributes/message", "required"}
             ]
    end

    test "answers 402 when the project has used its allowance", context do
      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _action,
                                                                        _ctx ->
        {:error, :too_many_queries,
         %Lightning.Extensions.Message{text: "AI limit reached"}}
      end)

      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/projects/#{context.project}/ai_sessions",
          start_body(%{"kind" => "workflow", "message" => %{"content" => "Hi"}})
        )

      assert %{"code" => "exceeds_limit"} = json_response(conn, 402)
    end
  end

  describe "POST /api/v3/ai_sessions/:id/messages" do
    setup %{project: project, workflow: workflow} do
      session =
        insert(:workflow_chat_session,
          project: project,
          workflow: workflow,
          user: insert(:user)
        )

      %{session: session}
    end

    test "a viewer sends a message, answered 201 pending",
         %{session: session} = context do
      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/ai_sessions/#{session.id}/messages",
            message_body(%{"content" => "Now add error handling"})
          )
        end)

      assert %{
               "data" => %{
                 "type" => "ai_messages",
                 "attributes" => %{"role" => "user", "status" => "pending"}
               }
             } = json_response(conn, 201)
    end

    test "refuses a step from another project", %{session: session} = context do
      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/ai_sessions/#{session.id}/messages",
          message_body(%{
            "content" => "Look at this",
            "attach" => %{"io" => true, "step_id" => Ecto.UUID.generate()},
            "extra" => true
          })
        )

      assert %{"errors" => errors} = json_response(conn, 422)

      assert errors |> Enum.map(&{&1["pointer"], &1["code"]}) |> Enum.sort() == [
               {"#/data/attributes/attach/step_id", "not_found"},
               {"#/data/attributes/extra", "unknown_key"}
             ]
    end
  end

  describe "POST /api/v3/ai_sessions/:id/messages/:message_id/retries" do
    setup %{project: project, workflow: workflow, viewer: viewer} do
      session =
        insert(:workflow_chat_session,
          project: project,
          workflow: workflow,
          user: viewer
        )

      failed =
        insert(:chat_message,
          chat_session: session,
          user: viewer,
          role: :user,
          status: :error,
          meta: %{"request" => %{"attach" => %{"code" => true}}}
        )

      %{session: session, failed: failed}
    end

    test "a viewer retries a failed message, which is pending again",
         %{session: session, failed: failed} = context do
      conn =
        manual(fn ->
          post(
            viewer_conn(context),
            ~p"/api/v3/ai_sessions/#{session.id}/messages/#{failed.id}/retries"
          )
        end)

      assert %{"data" => %{"id" => id, "attributes" => %{"status" => "pending"}}} =
               json_response(conn, 201)

      assert id == failed.id
      assert Repo.reload(failed).status == :pending
    end

    test "refuses a message that didn't fail", %{session: session} = context do
      ok = insert(:assistant_chat_message, chat_session: session)

      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/ai_sessions/#{session.id}/messages/#{ok.id}/retries"
        )

      assert %{"errors" => [%{"path" => "message_id", "code" => "not_allowed"}]} =
               json_response(conn, 422)
    end

    test "answers 404 for a message in another chat, 400 for a bad id",
         %{session: session} = context do
      elsewhere =
        insert(:chat_message,
          chat_session: insert(:workflow_chat_session, project: context.project)
        )

      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/ai_sessions/#{session.id}/messages/#{elsewhere.id}/retries"
        )

      assert json_response(conn, 404)["code"] == "not_found"

      conn =
        post(
          viewer_conn(context),
          ~p"/api/v3/ai_sessions/#{session.id}/messages/nope/retries"
        )

      assert %{
               "code" => "invalid_parameter",
               "errors" => [%{"path" => "message_id"}]
             } =
               json_response(conn, 400)
    end
  end

  describe "returning to earlier chats" do
    setup %{project: project, workflow: workflow, job: job} do
      someone_else = insert(:user)
      insert(:project_user, project: project, user: someone_else, role: :editor)

      older =
        insert(:workflow_chat_session,
          project: project,
          workflow: workflow,
          user: someone_else,
          updated_at: ~U[2026-01-01 00:00:00Z]
        )

      newer =
        insert(:workflow_chat_session,
          project: project,
          workflow: workflow,
          user: someone_else,
          updated_at: ~U[2026-02-01 00:00:00Z]
        )

      insert(:user_chat_message, chat_session: newer, user: someone_else)
      insert(:assistant_chat_message, chat_session: newer)

      job_session =
        insert(:job_chat_session, job: job, project: nil, user: someone_else)

      %{older: older, newer: newer, job_session: job_session}
    end

    test "lists a workflow's chats, anyone's, newest first, without messages",
         %{workflow: workflow, older: older, newer: newer} = context do
      conn =
        get(
          viewer_conn(context),
          ~p"/api/v3/projects/#{context.project}/ai_sessions?workflow_id=#{workflow.id}"
        )

      assert %{"data" => data, "meta" => meta, "links" => links} =
               json_response(conn, 200)

      assert Enum.map(data, & &1["id"]) == [newer.id, older.id]
      assert [%{"attributes" => %{"message_count" => 2} = attributes} | _] = data
      refute Map.has_key?(attributes, "messages")
      assert meta["total_entries"] == 2
      assert links["self"] =~ "workflow_id=#{workflow.id}"
    end

    test "lists a job's chats, the job's project read through its workflow",
         %{job: job, job_session: job_session} = context do
      conn =
        get(
          viewer_conn(context),
          ~p"/api/v3/projects/#{context.project}/ai_sessions?job_id=#{job.id}"
        )

      assert [%{"id" => id, "attributes" => %{"kind" => "job_code"}}] =
               json_response(conn, 200)["data"]

      assert id == job_session.id
    end

    test "needs job_id or workflow_id, not both", context do
      path = ~p"/api/v3/projects/#{context.project}/ai_sessions"

      assert %{"errors" => [%{"parameter" => "job_id", "code" => "required"}]} =
               viewer_conn(context) |> get(path) |> json_response(400)

      assert %{
               "errors" => [
                 %{"parameter" => "workflow_id", "code" => "exclusive"}
               ]
             } =
               viewer_conn(context)
               |> get(path, %{
                 "job_id" => Ecto.UUID.generate(),
                 "workflow_id" => Ecto.UUID.generate()
               })
               |> json_response(400)
    end

    test "a collaborator reads another's chat with its messages, oldest first",
         %{newer: newer} = context do
      conn = get(viewer_conn(context), ~p"/api/v3/ai_sessions/#{newer.id}")

      assert %{
               "data" => %{"id" => id, "attributes" => %{"messages" => messages}}
             } =
               json_response(conn, 200)

      assert id == newer.id
      assert Enum.map(messages, & &1["role"]) == ["user", "assistant"]
    end
  end
end
