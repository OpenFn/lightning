Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Ai.Ai02Test do
  @moduledoc """
  AI-02: Viewer can ask the AI assistant about a job's code.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Ai.Helpers,
    except: [assert_problem: 3]

  alias Lightning.Repo
  alias LightningWeb.ExperimentChecks.Ai.Helpers

  @moduletag :capture_log

  setup do
    ai_on()
    project = insert(:project)
    {viewer, conn} = member(project, :viewer)
    accept_disclaimer(conn, viewer)
    wf = workflow(project) |> Repo.preload(:jobs)
    [job | _] = wf.jobs
    %{project: project, viewer: viewer, conn: conn, workflow: wf, job: job}
  end

  @tag story: "AI-02", story_line: "story"
  test "AI-02 story a viewer starts a job_code session about a job and gets it back with the first message pending",
       %{conn: conn, project: project, job: job} do
    answer =
      start(conn, project.id, start_body("job_code", job.id, "Why does this job fail?"))

    assert answer.status == 201, answer.resp_body
    session = resource(answer)

    assert session["type"] == "ai_sessions"
    assert {:ok, _} = Ecto.UUID.cast(session["id"])
    assert session["kind"] == "job_code"
    assert session["job_id"] == job.id

    assert [first] = session["messages"]
    assert first["role"] == "user"
    assert first["content"] == "Why does this job fail?"
    assert first["status"] == "pending"
  end

  @tag story: "AI-02", story_line: "req:1"
  test "AI-02 req:1 a message can attach the logs and step data of a run in the project",
       %{conn: conn, viewer: viewer, workflow: wf, job: job} do
    run = run_in(wf)
    session = job_session(job, viewer)
    before = message_count()

    answer =
      post(conn, "/api/ai_sessions/#{session.id}/messages", %{
        "content" => "Explain the error in this run",
        "attach" => %{"code" => true, "logs" => true, "io" => true, "run_id" => run.id}
      })

    assert answer.status == 201, answer.resp_body
    message = resource(answer)
    assert message["role"] == "user"
    assert message["content"] == "Explain the error in this run"
    assert message["status"] == "pending"
    assert message_count() == before + 1
  end

  @tag story: "AI-02", story_line: "scen:instance.feature_off"
  test "AI-02 scen:instance.feature_off the assistant is not offered when the instance has it off",
       %{conn: conn, project: project, job: job} do
    ai_off()
    before = session_count()

    answer = start(conn, project.id, start_body("job_code", job.id))

    refute answer.status in 200..299,
           "an instance without the assistant started a session: #{answer.resp_body}"

    assert session_count() == before

    instance = get(conn, "/api/instance")

    if instance.status == 200 do
      assert resource(instance)["ai_assistant"] == false
    end
  end

  @tag story: "AI-02", story_line: "cross:role.none"
  test "AI-02 cross:role.none a caller who isn't a collaborator is refused 403 forbidden",
       %{project: project, job: job} do
    stranger = insert(:user)
    conn = session(stranger)
    accept_disclaimer(conn, stranger)
    before = session_count()

    conn
    |> start(project.id, start_body("job_code", job.id))
    |> Helpers.assert_problem(403, :forbidden)

    assert session_count() == before
  end

  @tag story: "AI-02", story_line: "cross:auth.mfa_missing"
  test "AI-02 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden" do
    {project, user, conn} = mfa_project(:viewer)
    accept_disclaimer(conn, user)
    [job | _] = (workflow(project) |> Repo.preload(:jobs)).jobs
    before = session_count()

    conn
    |> start(project.id, start_body("job_code", job.id))
    |> Helpers.assert_problem(403, :forbidden)

    assert session_count() == before
  end

  @tag story: "AI-02", story_line: "cross:project.scheduled_for_deletion"
  test "AI-02 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion" do
    {project, user, conn} = doomed_project(:viewer)
    accept_disclaimer(conn, user)
    [job | _] = (workflow(project) |> Repo.preload(:jobs)).jobs
    before = session_count()

    conn
    |> start(project.id, start_body("job_code", job.id))
    |> Helpers.assert_problem(409, :scheduled_for_deletion)

    assert session_count() == before
  end

  @tag story: "AI-02", story_line: "cross:auth.missing_grant"
  test "AI-02 cross:auth.missing_grant a personal access token or service account token can't start a session",
       %{project: project, viewer: viewer, job: job} do
    before = session_count()

    for conn <- [pat(viewer), service_account(["projects:write"])] do
      conn
      |> start(project.id, start_body("job_code", job.id))
      |> assert_token_refused()
    end

    assert session_count() == before
  end
end
