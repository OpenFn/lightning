Code.require_file("helpers.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Ai.Ai03Test do
  @moduledoc """
  AI-03: Editor can apply the assistant's suggested changes.

  Over HTTP, applying a suggestion is reading the assistant message's `code`
  from the session and saving it to the job with the workflow update route.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Ai.Helpers,
    except: [assert_problem: 3]

  alias Lightning.Repo
  alias LightningWeb.ExperimentChecks.Ai.Helpers

  @moduletag :capture_log

  @suggestion "fn(state => ({ ...state, mapped: true }))"

  setup do
    ai_on()
    project = insert(:project)
    {editor, conn} = member(project, :editor)
    wf = workflow(project) |> Repo.preload(:jobs)
    [job | _] = wf.jobs

    session =
      workflow_session(project, wf, editor, [
        [role: :user, content: "Map the patients"],
        [role: :assistant, content: "Here is the code", code: @suggestion, user: nil]
      ])

    %{project: project, editor: editor, conn: conn, workflow: wf, job: job, session: session}
  end

  defp workflow_path(project, wf), do: "/api/projects/#{project.id}/workflows/#{wf.id}"

  # The update body: every job, trigger and edge as read, with `job_id`'s body
  # replaced.
  defp update_body(stored, job_id, body) do
    jobs =
      Enum.map(stored["jobs"], fn
        %{"id" => ^job_id} = job -> Map.put(job, "body", body)
        job -> job
      end)

    %{"jobs" => jobs, "triggers" => stored["triggers"], "edges" => stored["edges"]}
  end

  defp read_workflow(conn, project, wf) do
    answer = get(conn, workflow_path(project, wf))
    assert answer.status == 200, answer.resp_body
    body(answer)["workflow"]
  end

  defp job_body(stored, job_id),
    do: Enum.find(stored["jobs"], &(&1["id"] == job_id))["body"]

  @tag story: "AI-03", story_line: "story"
  test "AI-03 story an editor saves the assistant's suggested code to the job",
       %{conn: conn, project: project, workflow: wf, job: job, session: session} do
    read = get(conn, "/api/ai_sessions/#{session.id}")
    assert read.status == 200, read.resp_body

    suggestion =
      resource(read)["messages"]
      |> Enum.find(&(&1["role"] == "assistant"))
      |> Map.fetch!("code")

    assert suggestion == @suggestion

    stored = read_workflow(conn, project, wf)

    applied = patch(conn, workflow_path(project, wf), update_body(stored, job.id, suggestion))
    assert applied.status == 200, applied.resp_body
    assert job_body(body(applied)["workflow"], job.id) == @suggestion

    assert job_body(read_workflow(conn, project, wf), job.id) == @suggestion
  end

  @tag story: "AI-03", story_line: "req:1"
  test "AI-03 req:1 an applied suggestion can be reverted to the code before it",
       %{conn: conn, project: project, workflow: wf, job: job} do
    stored = read_workflow(conn, project, wf)
    original = job_body(stored, job.id)

    applied = patch(conn, workflow_path(project, wf), update_body(stored, job.id, @suggestion))
    assert applied.status == 200, applied.resp_body

    reverted =
      patch(conn, workflow_path(project, wf), update_body(body(applied)["workflow"], job.id, original))

    assert reverted.status == 200, reverted.resp_body
    assert job_body(read_workflow(conn, project, wf), job.id) == original
  end

  @tag story: "AI-03", story_line: "cross:role.none"
  test "AI-03 cross:role.none a caller who isn't a collaborator is refused 403 forbidden and the job is unchanged",
       %{conn: conn, project: project, workflow: wf, job: job} do
    stored = read_workflow(conn, project, wf)
    stranger = session(insert(:user))

    stranger
    |> patch(workflow_path(project, wf), update_body(stored, job.id, @suggestion))
    |> Helpers.assert_problem(403, :forbidden)

    assert Repo.reload!(job).body == job.body
  end

  @tag story: "AI-03", story_line: "cross:auth.mfa_missing"
  test "AI-03 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403 forbidden" do
    {project, _user, conn} = mfa_project(:editor)
    wf = workflow(project) |> Repo.preload(:jobs)
    [job | _] = wf.jobs

    conn
    |> patch(workflow_path(project, wf), %{
      "jobs" => [%{"id" => job.id, "name" => job.name, "body" => @suggestion}]
    })
    |> Helpers.assert_problem(403, :forbidden)

    assert Repo.reload!(job).body == job.body
  end

  @tag story: "AI-03", story_line: "cross:project.scheduled_for_deletion"
  test "AI-03 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion" do
    {project, _user, conn} = doomed_project(:editor)
    wf = workflow(project) |> Repo.preload(:jobs)
    [job | _] = wf.jobs

    conn
    |> patch(workflow_path(project, wf), %{
      "jobs" => [%{"id" => job.id, "name" => job.name, "body" => @suggestion}]
    })
    |> Helpers.assert_problem(409, :scheduled_for_deletion)

    assert Repo.reload!(job).body == job.body
  end

  @tag story: "AI-03", story_line: "cross:auth.missing_grant"
  test "AI-03 cross:auth.missing_grant a service account token without projects:write is refused 403 insufficient_scope",
       %{conn: conn, project: project, workflow: wf, job: job} do
    stored = read_workflow(conn, project, wf)

    answer =
      ["users:read"]
      |> service_account()
      |> patch(workflow_path(project, wf), update_body(stored, job.id, @suggestion))
      |> Helpers.assert_problem(403, :insufficient_scope)

    assert body(answer)["scope"] == "projects:write"
    assert Repo.reload!(job).body == job.body
  end
end
