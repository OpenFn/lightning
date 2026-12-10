Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Ai.Ai01Test do
  @moduledoc """
  AI-01: Viewer can ask the AI assistant to design or change a workflow.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Ai.Helpers,
    except: [assert_problem: 3]

  alias LightningWeb.ExperimentChecks.Ai.Helpers

  @moduletag :capture_log

  setup do
    ai_on()
    project = insert(:project)
    {viewer, conn} = member(project, :viewer)
    accept_disclaimer(conn, viewer)
    %{project: project, viewer: viewer, conn: conn, workflow: workflow(project)}
  end

  @tag story: "AI-01", story_line: "story"
  test "AI-01 story a viewer starts a workflow session with a first message and gets it back pending",
       %{conn: conn, project: project, workflow: workflow} do
    answer =
      start(conn, project.id, start_body("workflow", workflow.id, "Add a step that maps patients"))

    assert answer.status == 201, answer.resp_body
    session = resource(answer)

    assert session["type"] == "ai_sessions"
    assert {:ok, _} = Ecto.UUID.cast(session["id"])
    assert session["kind"] == "workflow"
    assert session["workflow_id"] == workflow.id
    assert session["job_id"] == nil

    assert [first] = session["messages"]
    assert first["role"] == "user"
    assert first["content"] == "Add a step that maps patients"
    assert first["status"] == "pending"

    fetched = get(conn, "/api/ai_sessions/#{session["id"]}")
    assert fetched.status == 200, fetched.resp_body
    assert resource(fetched)["id"] == session["id"]
  end

  @tag story: "AI-01", story_line: "scen:instance.feature_off"
  test "AI-01 scen:instance.feature_off the assistant is not offered when the instance has it off",
       %{conn: conn, project: project, workflow: workflow} do
    ai_off()
    before = session_count()

    answer = start(conn, project.id, start_body("workflow", workflow.id))

    refute answer.status in 200..299,
           "an instance without the assistant started a session: #{answer.resp_body}"

    assert session_count() == before

    instance = get(conn, "/api/instance")

    if instance.status == 200 do
      assert resource(instance)["ai_assistant"] == false
    end
  end

  @tag story: "AI-01", story_line: "cross:role.none"
  test "AI-01 cross:role.none a caller who isn't a collaborator is refused 403 forbidden",
       %{project: project, workflow: workflow} do
    stranger = insert(:user)
    conn = session(stranger)
    accept_disclaimer(conn, stranger)
    before = session_count()

    conn
    |> start(project.id, start_body("workflow", workflow.id))
    |> Helpers.assert_problem(403, :forbidden)

    assert session_count() == before
  end

  @tag story: "AI-01", story_line: "cross:auth.mfa_missing"
  test "AI-01 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden" do
    {project, user, conn} = mfa_project(:viewer)
    accept_disclaimer(conn, user)
    wf = workflow(project)
    before = session_count()

    conn
    |> start(project.id, start_body("workflow", wf.id))
    |> Helpers.assert_problem(403, :forbidden)

    assert session_count() == before
  end

  @tag story: "AI-01", story_line: "cross:project.scheduled_for_deletion"
  test "AI-01 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion" do
    {project, user, conn} = doomed_project(:viewer)
    accept_disclaimer(conn, user)
    wf = workflow(project)
    before = session_count()

    conn
    |> start(project.id, start_body("workflow", wf.id))
    |> Helpers.assert_problem(409, :scheduled_for_deletion)

    assert session_count() == before
  end

  @tag story: "AI-01", story_line: "cross:auth.missing_grant"
  test "AI-01 cross:auth.missing_grant a personal access token or service account token can't start a session",
       %{project: project, viewer: viewer, workflow: workflow} do
    before = session_count()

    for conn <- [pat(viewer), service_account(["projects:write"])] do
      conn
      |> start(project.id, start_body("workflow", workflow.id))
      |> assert_token_refused()
    end

    assert session_count() == before
  end
end
