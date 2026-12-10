defmodule LightningWeb.API.AiSessions.MessagesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.AiAssistant.MessageProcessor
  alias Lightning.Repo

  setup :assistant_on

  setup %{conn: conn} do
    %{conn: conn, project: project, user: user} = member(conn, :viewer)
    workflow = insert(:workflow, project: project)
    job = insert(:job, workflow: workflow)

    session =
      insert(:chat_session,
        user: user,
        session_type: "job_code",
        job: job,
        project: project
      )

    %{
      conn: conn,
      project: project,
      user: user,
      workflow: workflow,
      job: job,
      session: session
    }
  end

  describe "sending a message" do
    test "a viewer asks about the job as it is in the editor, with a step's input and output",
         %{
           conn: conn,
           session: session,
           workflow: workflow,
           job: job,
           user: user
         } do
      run = insert_run(workflow)
      step = insert_step(run, job)

      conn =
        Oban.Testing.with_testing_mode(:manual, fn ->
          post(conn, ~p"/api/ai_sessions/#{session.id}/messages", %{
            "content" => "Why is the output empty?",
            "context" => %{
              "name" => "Map patients",
              "body" => "fn(state => ({}))",
              "adaptor" => "@openfn/language-common@latest"
            },
            "attach" => %{"io" => true, "step_id" => step.id}
          })
        end)

      message = Repo.get_by!(ChatMessage, chat_session_id: session.id)

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "ai_messages",
                 "id" => message.id,
                 "attributes" => %{
                   "role" => "user",
                   "content" => "Why is the output empty?",
                   "code" => nil,
                   "status" => "pending",
                   "applied" => nil,
                   "inserted_at" => json_time(message.inserted_at)
                 }
               }
             }

      assert message.user_id == user.id
      assert message.job_id == job.id
      assert_enqueued(worker: MessageProcessor, args: %{message_id: message.id})

      session = Repo.get!(ChatSession, session.id)

      assert session.meta["message_options"] == %{
               "log" => false,
               "attach_io_data" => true,
               "step_id" => step.id
             }

      assert session.meta["follow_run_id"] == run.id

      assert %{
               "job_body" => "fn(state => ({}))",
               "job_adaptor" => "@openfn/language-common@latest",
               "job_name" => "Map patients"
             } = session.meta["runtime_context"]
    end

    test "a step from another project is refused, and nothing is sent", %{
      conn: conn,
      session: session
    } do
      other = insert(:workflow)
      step = insert_step(insert_run(other), insert(:job, workflow: other))

      conn
      |> post(~p"/api/ai_sessions/#{session.id}/messages", %{
        "content" => "Look at this",
        "attach" => %{"io" => true, "step_id" => step.id}
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/attach",
          "code" => "not_found",
          "detail" => "names a step not in this project"
        }
      ])

      refute Repo.exists?(ChatMessage)
    end

    test "logs without a run or step to take them from are refused", %{
      conn: conn,
      session: session
    } do
      conn
      |> post(~p"/api/ai_sessions/#{session.id}/messages", %{
        "content" => "Look at this",
        "attach" => %{"logs" => true}
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/attach",
          "code" => "required",
          "detail" => "needs a run_id or step_id to attach logs or io"
        }
      ])
    end

    test "a project that has used its allowance sends nothing", %{
      conn: conn,
      session: session
    } do
      allowance_spent()

      conn
      |> post(~p"/api/ai_sessions/#{session.id}/messages", %{"content" => "Hi"})
      |> assert_problem(402, :exceeds_limit, [])

      refute Repo.exists?(ChatMessage)
    end
  end

  describe "retrying a failed message" do
    test "a viewer asks again, with what the message first sent", %{
      conn: conn,
      session: session,
      user: user,
      workflow: workflow
    } do
      run = insert_run(workflow)

      failed =
        insert(:chat_message,
          chat_session: session,
          user: user,
          role: :user,
          status: :error,
          content: "Why does this fail?",
          meta: %{
            "message_options" => %{
              "log" => true,
              "attach_io_data" => false,
              "step_id" => nil
            },
            "follow_run_id" => run.id
          }
        )

      conn =
        Oban.Testing.with_testing_mode(:manual, fn ->
          post(
            conn,
            ~p"/api/ai_sessions/#{session.id}/messages/#{failed.id}/retries"
          )
        end)

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "ai_messages",
                 "id" => failed.id,
                 "attributes" => %{
                   "role" => "user",
                   "content" => "Why does this fail?",
                   "code" => nil,
                   "status" => "pending",
                   "applied" => nil,
                   "inserted_at" => json_time(failed.inserted_at)
                 }
               }
             }

      assert_enqueued(worker: MessageProcessor, args: %{message_id: failed.id})

      session = Repo.get!(ChatSession, session.id)
      assert session.meta["follow_run_id"] == run.id
      assert session.meta["message_options"]["log"] == true
    end

    test "only a failed message of the session can be retried", %{
      conn: conn,
      session: session,
      user: user
    } do
      answered =
        insert(:chat_message,
          chat_session: session,
          user: user,
          role: :user,
          status: :success
        )

      conn
      |> post(~p"/api/ai_sessions/#{session.id}/messages/#{answered.id}/retries")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "message_id",
          "code" => "not_allowed",
          "detail" => "is not a failed message"
        }
      ])

      elsewhere = insert(:chat_message, status: :error)

      for {message_id, status, code, entries} <- [
            {elsewhere.id, 404, :not_found, []},
            {Ecto.UUID.generate(), 404, :not_found, []},
            {"not-a-uuid", 400, :invalid_parameter,
             [
               %{
                 "path" => "message_id",
                 "code" => "type",
                 "detail" => "is not a UUID"
               }
             ]}
          ] do
        conn
        |> post(
          ~p"/api/ai_sessions/#{session.id}/messages/#{message_id}/retries"
        )
        |> assert_problem(status, code, entries)
      end
    end

    test "a project that has used its allowance retries nothing", %{
      conn: conn,
      session: session,
      user: user
    } do
      allowance_spent()

      failed =
        insert(:chat_message,
          chat_session: session,
          user: user,
          role: :user,
          status: :error
        )

      conn
      |> post(~p"/api/ai_sessions/#{session.id}/messages/#{failed.id}/retries")
      |> assert_problem(402, :exceeds_limit, [])

      assert Repo.reload!(failed).status == :error
    end
  end
end
