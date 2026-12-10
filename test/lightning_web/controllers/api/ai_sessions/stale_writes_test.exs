defmodule LightningWeb.API.AiSessions.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Ecto.Query
  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Repo

  setup :assistant_on

  describe "stale writes" do
    test "a session deleted while a message is sent to it", %{conn: conn} do
      %{conn: conn, project: project, workflow: workflow, user: user} =
        member_with_session(conn, :viewer)

      session =
        insert(:chat_session,
          session_type: "workflow_template",
          project: project,
          workflow: workflow,
          user: user
        )

      run =
        insert(:run,
          work_order: build(:workorder, workflow: workflow),
          dataclip: build(:dataclip),
          starting_job: build(:job, workflow: workflow)
        )

      # The attached run is checked after the session is read and before the
      # message is written.
      after_first_query("runs", run.id, fn _run_id ->
        Repo.delete_all(from s in ChatSession, where: s.id == ^session.id)
      end)

      conn =
        post(conn, ~p"/api/ai_sessions/#{session.id}/messages", %{
          "content" => "Still there?",
          "attach" => %{"logs" => true, "run_id" => run.id}
        })

      assert_problem(conn, 409, :concurrent_edit, [])
      assert is_nil(Repo.get(ChatSession, session.id))
      assert Repo.aggregate(ChatMessage, :count) == 0
    end
  end
end
