defmodule LightningWeb.API.AiSessions.ApplyingWorkflowsTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.AppliedChange
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  setup [:assistant_on, :isolated_adaptors, :known_adaptors]

  defp known_adaptors(_context) do
    seed_ready_catalogue()
    ensure_adaptor("@openfn/language-http@latest")
    ensure_adaptor("@openfn/language-common@latest")
    :ok
  end

  @yaml """
  name: Intake
  jobs:
    fetch:
      name: Fetch patients
      adaptor: "@openfn/language-http@latest"
      body: "get('/patients')"
    load:
      name: Load records
      adaptor: "@openfn/language-common@latest"
      body: "fn(state => state)"
  triggers:
    webhook:
      type: webhook
      enabled: true
  edges:
    webhook->fetch:
      source_trigger: webhook
      target_job: fetch
      condition_type: always
    fetch->load:
      source_job: fetch
      target_job: load
      condition_type: on_job_success
  """

  defp suggest(session, code) do
    insert(:chat_message,
      chat_session: session,
      user: nil,
      role: :assistant,
      status: :success,
      content: "Here is a workflow",
      code: code
    )
  end

  defp apply_path(session, message),
    do: ~p"/api/ai_sessions/#{session.id}/messages/#{message.id}/applied_changes"

  defp workflow_with_parts(id),
    do: Workflows.get_workflow(id, include: [:jobs, :edges, :triggers])

  describe "applying a workflow suggestion" do
    test "replaces the session's workflow, and reverting puts it back", %{
      conn: conn
    } do
      %{conn: conn, project: project, workflow: workflow, job: job, user: user} =
        member_with_session(conn, :editor)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          user: user
        )

      message = suggest(session, @yaml)

      body = json_response(post(conn, apply_path(session, message)), 201)

      applied = workflow_with_parts(workflow.id)

      assert applied.jobs |> Enum.map(& &1.name) |> Enum.sort() ==
               ["Fetch patients", "Load records"]

      assert length(applied.edges) == 2
      assert [%{type: :webhook}] = applied.triggers

      assert %{"workflow_id" => workflow_id, "created_workflow" => false} =
               body["data"]["attributes"]

      assert workflow_id == workflow.id

      conn =
        delete(
          conn,
          ~p"/api/ai_sessions/#{session.id}/applied_changes/#{body["data"]["id"]}"
        )

      assert json_response(conn, 200)["data"]["attributes"]["reverted_at"]

      reverted = workflow_with_parts(workflow.id)
      assert Enum.map(reverted.jobs, & &1.id) == [job.id]
      assert hd(reverted.jobs).body == "fn(state => state)"
    end

    test "designs a new workflow in the project when the session has none",
         %{conn: conn} do
      %{conn: conn, project: project, user: user} =
        member_with_session(conn, :editor)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project,
          user: user
        )

      message = suggest(session, @yaml)

      conn = post(conn, apply_path(session, message))

      assert %{"created_workflow" => true, "workflow_id" => workflow_id} =
               json_response(conn, 201)["data"]["attributes"]

      created = workflow_with_parts(workflow_id)
      assert created.project_id == project.id
      assert created.name == "Intake 1"
      assert length(created.jobs) == 2
      assert Repo.get!(ChatSession, session.id).workflow_id == workflow_id
    end

    test "code that isn't a workflow is refused", %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :editor)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          user: user
        )

      message =
        suggest(session, """
        jobs:
          a:
            name: A
            body: x
        edges:
          a->b:
            source_job: a
            target_job: b
        """)

      conn = post(conn, apply_path(session, message))

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "message_id",
          "code" => "invalid",
          "detail" => "has an edge to a job it doesn't define"
        }
      ])

      assert Repo.aggregate(AppliedChange, :count) == 0
    end

    test "stale writes: a workflow changed since it was applied is not reverted",
         %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :editor)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          user: user
        )

      message = suggest(session, @yaml)

      change_id =
        json_response(post(conn, apply_path(session, message)), 201)["data"][
          "id"
        ]

      {:ok, edited} =
        workflow.id
        |> workflow_with_parts()
        |> Workflow.changeset(%{"name" => "Renamed by hand"})
        |> Workflows.save_workflow(user)

      conn =
        delete(
          conn,
          ~p"/api/ai_sessions/#{session.id}/applied_changes/#{change_id}"
        )

      assert_problem(conn, 409, :concurrent_edit, [])
      assert workflow_with_parts(workflow.id).lock_version == edited.lock_version
      assert workflow_with_parts(workflow.id).name == "Renamed by hand"
    end
  end
end
