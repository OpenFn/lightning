defmodule LightningWeb.API.AiSessions.StartingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ApiAiSessionHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.AiAssistant.ChatSession
  alias Lightning.AiAssistant.MessageProcessor
  alias Lightning.Repo

  setup :assistant_on

  describe "starting a session about a workflow" do
    test "a viewer asks the assistant to design a workflow, and the first message waits its turn",
         %{conn: conn} do
      %{conn: conn, project: project, user: user} = member(conn, :viewer)

      # Queued, not run, so the message is still waiting when it answers.
      conn =
        Oban.Testing.with_testing_mode(:manual, fn ->
          post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
            "kind" => "workflow",
            "content" => "Fetch patients from DHIS2 every hour"
          })
        end)

      session = Repo.one!(ChatSession) |> Repo.preload(:messages)
      [message] = session.messages

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "ai_sessions",
                 "id" => session.id,
                 "attributes" => %{
                   "title" => "Fetch patients from DHIS2 every hour",
                   "kind" => "workflow",
                   "job_id" => nil,
                   "workflow_id" => nil,
                   "message_count" => 1,
                   "messages" => [
                     %{
                       "id" => message.id,
                       "role" => "user",
                       "content" => "Fetch patients from DHIS2 every hour",
                       "code" => nil,
                       "status" => "pending",
                       "applied" => nil,
                       "inserted_at" => json_time(message.inserted_at)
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

      assert session.project_id == project.id
      assert session.user_id == user.id
      assert session.session_type == "workflow_template"
      assert_enqueued(worker: MessageProcessor, args: %{message_id: message.id})
    end

    test "naming an existing workflow asks the assistant to change it", %{
      conn: conn
    } do
      %{conn: conn, project: project} = member(conn, :viewer)
      workflow = insert(:workflow, project: project)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "workflow",
          "workflow_id" => workflow.id,
          "content" => "Add a step that emails me failures"
        })

      assert %{"kind" => "workflow", "workflow_id" => workflow_id} =
               json_response(conn, 201)["data"]["attributes"]

      assert workflow_id == workflow.id
    end
  end

  describe "starting a session about a job's code" do
    test "a viewer asks about a job, with the logs of the run they are viewing",
         %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow)
      run = insert_run(workflow)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "job_code",
          "job_id" => job.id,
          "content" => "Why does this fail?",
          "attach" => %{"logs" => true, "run_id" => run.id}
        })

      assert %{"kind" => "job_code", "job_id" => job_id} =
               json_response(conn, 201)["data"]["attributes"]

      assert job_id == job.id

      session = Repo.one!(ChatSession) |> Repo.preload(:messages)

      assert session.meta["follow_run_id"] == run.id

      assert session.meta["message_options"] == %{
               "log" => true,
               "attach_io_data" => false,
               "step_id" => nil
             }

      assert [%{meta: %{"follow_run_id" => run_id}}] = session.messages
      assert run_id == run.id
    end
  end

  describe "refusals" do
    test "an instance without the assistant doesn't offer it", %{conn: conn} do
      assistant_off()
      %{conn: conn, project: project} = member(conn, :owner)

      conn
      |> post(~p"/api/projects/#{project.id}/ai_sessions", %{
        "kind" => "workflow",
        "content" => "Hello"
      })
      |> assert_problem(501, :not_implemented, [])

      refute Repo.exists?(ChatSession)
    end

    test "every problem with the body is reported together", %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)
      other_job = insert(:job)
      run = insert_run(insert(:workflow))

      for {body, entries} <- [
            {%{"content" => "Hi"},
             [
               %{
                 "pointer" => "#/kind",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{"kind" => "chat", "content" => "Hi"},
             [
               %{
                 "pointer" => "#/kind",
                 "code" => "not_allowed",
                 "detail" => "must be job_code or workflow"
               }
             ]},
            {%{"kind" => "job_code", "content" => ""},
             [
               %{
                 "pointer" => "#/content",
                 "code" => "required",
                 "detail" => "can't be blank"
               },
               %{
                 "pointer" => "#/job_id",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{
               "kind" => "job_code",
               "job_id" => other_job.id,
               "content" => "Hi"
             },
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "not_found",
                 "detail" => "does not exist"
               }
             ]},
            {%{
               "kind" => "workflow",
               "content" => "Hi",
               "attach" => %{"logs" => true, "run_id" => run.id}
             },
             [
               %{
                 "pointer" => "#/attach",
                 "code" => "not_found",
                 "detail" => "names a run not in this project"
               }
             ]},
            {%{"kind" => "workflow", "content" => "Hi", "colour" => "red"},
             [
               %{
                 "pointer" => "#/colour",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        conn
        |> post(~p"/api/projects/#{project.id}/ai_sessions", body)
        |> assert_problem(422, :invalid, entries)
      end

      refute Repo.exists?(ChatSession)
    end

    test "a body that isn't a JSON object is malformed", %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)

      conn
      |> dispatch(
        @endpoint,
        :post,
        "/api/projects/#{project.id}/ai_sessions",
        "[1]"
      )
      |> assert_problem(400, :malformed, [])
    end

    test "a message longer than 10,000 characters is refused", %{conn: conn} do
      %{conn: conn, project: project} = member(conn, :viewer)

      conn
      |> post(~p"/api/projects/#{project.id}/ai_sessions", %{
        "kind" => "workflow",
        "content" => String.duplicate("a", 10_001)
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/content",
          "code" => "too_long",
          "detail" => "should be at most 10000 character(s)"
        }
      ])
    end

    test "a project that has used its AI allowance starts no session", %{
      conn: conn
    } do
      allowance_spent()
      %{conn: conn, project: project} = member(conn, :owner)

      conn
      |> post(~p"/api/projects/#{project.id}/ai_sessions", %{
        "kind" => "workflow",
        "content" => "Hello"
      })
      |> assert_problem(402, :exceeds_limit, [])

      refute Repo.exists?(ChatSession)
    end
  end
end
