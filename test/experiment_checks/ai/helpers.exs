defmodule LightningWeb.ExperimentChecks.Ai.Helpers do
  @moduledoc """
  Shared setup for the frozen AI checks. Everything here uses only code that
  exists at the base commit: factories, ConnCase helpers, the session-token
  conn builder and the service-account helpers. Requests go through the
  router, as a client would send them.
  """
  import Plug.Conn
  import Phoenix.ConnTest
  import ExUnit.Assertions
  import Lightning.Factories

  alias Lightning.Repo

  @endpoint LightningWeb.Endpoint

  @doc "Turns the assistant on, as an instance with Apollo configured."
  def ai_on do
    Lightning.AiAssistantHelpers.stub_online()
  end

  @doc "Turns the assistant off, as an instance with nothing configured."
  def ai_off do
    Mox.stub(Lightning.MockConfig, :apollo, fn _key -> nil end)
  end

  @doc "A session-token conn for `user`, as Lightning's own app sends."
  def session(user),
    do: LightningWeb.API.SessionHelpers.session_conn(build_conn(), user)

  @doc "A user with `role` on `project`, and their session-token conn."
  def member(project, role) do
    user = insert(:user)
    insert(:project_user, user: user, project: project, role: role)
    {user, session(user)}
  end

  @doc """
  Accepts the AI disclaimer for `user` through the route the spec names for
  it: `ai_disclaimer_accepted` on `PATCH /api/users/:id`, for their own id.
  The answer isn't judged here.
  """
  def accept_disclaimer(conn, user) do
    patch(conn, "/api/users/#{user.id}", %{"ai_disclaimer_accepted" => true})
    :ok
  end

  @doc "A personal access token conn for `user`."
  def pat(user) do
    token = Lightning.Accounts.generate_api_token(user)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
  end

  @doc "A service account access token conn carrying `scopes`."
  def service_account(scopes) do
    {conn, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json"),
        scopes
      )

    conn
  end

  @doc "A project whose MFA requirement `user` (without MFA) doesn't meet."
  def mfa_project(role \\ :viewer) do
    project = insert(:project, requires_mfa: true)
    {user, conn} = member(project, role)
    {project, user, conn}
  end

  @doc "A project scheduled for deletion, with a member of `role`."
  def doomed_project(role \\ :viewer) do
    project =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now() |> DateTime.add(7, :day) |> DateTime.truncate(:second)
      )

    {user, conn} = member(project, role)
    {project, user, conn}
  end

  @doc "A saved workflow (webhook trigger, one job) in `project`."
  def workflow(project), do: insert(:simple_workflow, project: project)

  @doc "A saved AI session about `workflow`, started by `user`."
  def workflow_session(project, workflow, user, messages \\ []) do
    insert(:chat_session,
      session_type: "workflow_template",
      project: project,
      workflow: workflow,
      job: nil,
      user: user,
      expression: nil,
      adaptor: nil
    )
    |> with_messages(messages)
  end

  @doc "A saved AI session about `job`, started by `user`."
  def job_session(job, user, messages \\ []) do
    job = Repo.preload(job, [:workflow], force: true)

    insert(:chat_session,
      session_type: "job_code",
      job: job,
      project_id: job.workflow.project_id,
      user: user
    )
    |> with_messages(messages)
  end

  @doc """
  Inserts `messages`, keyword lists of chat message fields, into `session`
  one second apart, oldest first, and returns the session.
  """
  def with_messages(session, messages) do
    base = NaiveDateTime.utc_now() |> NaiveDateTime.add(-3600, :second)

    messages
    |> Enum.with_index()
    |> Enum.each(fn {attrs, i} ->
      at = NaiveDateTime.add(base, i, :second)

      insert(
        :chat_message,
        Keyword.merge([user: session.user, inserted_at: at, updated_at: at], attrs)
        |> Keyword.put(:chat_session, session)
      )
    end)

    session
  end

  @doc "A finished run of `workflow` with one step, in its project."
  def run_in(workflow) do
    workflow = Repo.preload(workflow, [:jobs, :triggers, :project])
    [job | _] = workflow.jobs
    [trigger | _] = workflow.triggers
    snapshot = insert(:snapshot, workflow: workflow, lock_version: 1)
    dataclip = insert(:dataclip, project: workflow.project, body: %{"a" => 1})

    work_order =
      insert(:workorder,
        workflow: workflow,
        snapshot: snapshot,
        trigger: trigger,
        dataclip: dataclip
      )

    insert(:run,
      work_order: work_order,
      snapshot: snapshot,
      starting_trigger: trigger,
      dataclip: dataclip,
      state: :failed,
      steps: [
        build(:step,
          job: job,
          snapshot: snapshot,
          input_dataclip: dataclip,
          exit_reason: "fail"
        )
      ]
    )
  end

  @doc "The decoded JSON body of `conn`."
  def body(conn), do: Jason.decode!(conn.resp_body)

  @doc """
  The resource in a `{"data": ...}` answer, flattened: its `attributes`
  merged over its `id`/`type`, or the object itself where it has no
  `attributes` member.
  """
  def resource(conn) do
    case body(conn) do
      %{"data" => %{"attributes" => attrs} = data} ->
        Map.merge(Map.take(data, ["id", "type"]), attrs)

      %{"data" => data} when is_map(data) ->
        data

      other ->
        other
    end
  end

  @doc "The list of resources in a `{\"data\": [...]}` answer, flattened."
  def resources(conn) do
    %{"data" => list} = body(conn)
    assert is_list(list)

    Enum.map(list, fn
      %{"attributes" => attrs} = data -> Map.merge(Map.take(data, ["id", "type"]), attrs)
      data -> data
    end)
  end

  @doc "The body for starting a session."
  def start_body(kind, target, content \\ "Help me with this") do
    key = if kind == "job_code", do: "job_id", else: "workflow_id"
    %{"kind" => kind, key => target, "message" => %{"content" => content}}
  end

  @doc "Starts a session over HTTP."
  def start(conn, project_id, body),
    do: post(conn, "/api/projects/#{project_id}/ai_sessions", body)

  @doc "Asserts `conn` answered the problem `code` at `status`."
  def assert_problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status} #{code}, got #{conn.status}: #{conn.resp_body}"

    assert body(conn)["code"] == Atom.to_string(code)
    conn
  end

  @doc """
  Asserts a token that can't do this was refused: the route takes only a
  session token, so a personal access token or a service account token is
  turned away with a 401 or 403 problem.
  """
  def assert_token_refused(conn) do
    assert conn.status in [401, 403],
           "expected the token to be refused, got #{conn.status}: #{conn.resp_body}"

    assert body(conn)["code"] in ["invalid_token", "forbidden", "insufficient_scope"]
    conn
  end

  @doc "The number of AI sessions saved."
  def session_count,
    do: Repo.aggregate(Lightning.AiAssistant.ChatSession, :count)

  @doc "The number of AI messages saved."
  def message_count,
    do: Repo.aggregate(Lightning.AiAssistant.ChatMessage, :count)
end
