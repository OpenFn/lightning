defmodule LightningWeb.API.AiSessions.StartingTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Repo

  setup :assistant_on

  describe "starting a session about a workflow" do
    test "a viewer starts one with its first message pending", %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :viewer)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "workflow",
          "workflow_id" => workflow.id,
          "message" => %{"content" => "Add a step that emails failures"}
        })

      body = json_response(conn, 201)
      session = Repo.get!(ChatSession, body["data"]["id"])

      assert session.project_id == project.id
      assert session.workflow_id == workflow.id
      assert session.user_id == user.id
      assert session.session_type == "workflow_template"

      assert %{
               "type" => "ai_sessions",
               "attributes" => %{
                 "kind" => "workflow",
                 "workflow_id" => workflow_id,
                 "job_id" => nil,
                 "message_count" => 1,
                 "messages" => [
                   %{
                     "role" => "user",
                     "content" => "Add a step that emails failures",
                     "code" => nil
                   }
                 ]
               }
             } = body["data"]

      assert workflow_id == workflow.id
    end

    test "designs a new workflow when no workflow is named", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :viewer)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "workflow",
          "message" => %{"content" => "Sync DHIS2 to a spreadsheet"}
        })

      assert %{"attributes" => %{"kind" => "workflow", "workflow_id" => nil}} =
               json_response(conn, 201)["data"]
    end
  end

  describe "starting a session about a job's code" do
    test "a viewer starts one about a job in the project", %{conn: conn} do
      %{conn: conn, project: project, job: job} =
        member_with_session(conn, :viewer)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "job_code",
          "job_id" => job.id,
          "message" => %{"content" => "Why does this fail on empty input?"}
        })

      body = json_response(conn, 201)

      assert %{
               "kind" => "job_code",
               "job_id" => job_id,
               "message_count" => 1
             } = body["data"]["attributes"]

      assert job_id == job.id
      assert Repo.get!(ChatSession, body["data"]["id"]).project_id == project.id
    end

    test "attaches the logs and data of the run being viewed", %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, job: job} =
        member_with_session(conn, :viewer)

      %{runs: [run]} =
        work_order =
        insert(:workorder,
          workflow: workflow,
          dataclip: build(:dataclip),
          runs: [build(:run, starting_job: job, dataclip: build(:dataclip))]
        )

      _ = work_order
      step = insert(:step, job: job, runs: [run])

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "job_code",
          "job_id" => job.id,
          "message" => %{
            "content" => "What went wrong in this run?",
            "context" => %{"body" => "fn(s => s)", "name" => "Map patients"},
            "attach" => %{
              "logs" => true,
              "run_id" => run.id,
              "io" => true,
              "step_id" => step.id
            }
          }
        })

      session = Repo.get!(ChatSession, json_response(conn, 201)["data"]["id"])

      assert session.meta["follow_run_id"] == run.id

      assert %{"log" => true, "attach_io_data" => true, "step_id" => step_id} =
               session.meta["message_options"]

      assert step_id == step.id
      assert session.meta["runtime_context"]["job_body"] == "fn(s => s)"
    end
  end

  describe "refusing a start" do
    test "every problem with the body is reported together", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :viewer)
      other_job = insert(:job)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "job_code",
          "job_id" => other_job.id,
          "message" => %{"content" => ""}
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/job_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        },
        %{
          "pointer" => "#/message/content",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "a run or step from another project is refused", %{conn: conn} do
      %{conn: conn, project: project, job: job} =
        member_with_session(conn, :viewer)

      elsewhere =
        insert(:run,
          work_order: build(:workorder),
          dataclip: build(:dataclip),
          starting_job: build(:job)
        )

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "job_code",
          "job_id" => job.id,
          "message" => %{
            "content" => "Look at this",
            "attach" => %{"logs" => true, "run_id" => elsewhere.id}
          }
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/message/attach/run_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end

    test "an unknown kind and a missing message", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :viewer)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "chat"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/kind",
          "code" => "invalid",
          "detail" => "must be job_code or workflow"
        },
        %{
          "pointer" => "#/message",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "a project over its AI allowance is refused", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :viewer)

      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :ai_usage}, _context ->
          {:error, :exceeds_limit,
           %Lightning.Extensions.Message{text: "AI limit reached"}}

        _action, _context ->
          {:error, :too_many_runs,
           %Lightning.Extensions.Message{text: "Too many runs"}}
      end)

      conn =
        post(conn, ~p"/api/projects/#{project.id}/ai_sessions", %{
          "kind" => "workflow",
          "message" => %{"content" => "Hello"}
        })

      assert_problem(conn, 402, :exceeds_limit, [])
      assert Repo.aggregate(ChatSession, :count) == 0
    end
  end
end
