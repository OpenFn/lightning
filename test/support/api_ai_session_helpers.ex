defmodule LightningWeb.ApiAiSessionHelpers do
  @moduledoc """
  Setup and expected bodies for the AI session API tests: a member of a
  project calling with Lightning's own session token, an instance with the
  assistant switched on or off, and the JSON a timestamp renders as.
  """
  import Lightning.Factories

  alias LightningWeb.API.SessionHelpers

  @doc """
  A user with `role` on a new project, and a conn carrying their session
  token. Options go to the project factory.
  """
  def member(conn, role, project_attrs \\ []) do
    user = insert(:user)

    project =
      insert(
        :project,
        Keyword.merge(
          [project_users: [%{user: user, role: role}]],
          project_attrs
        )
      )

    %{
      user: user,
      project: project,
      conn: SessionHelpers.session_conn(conn, user)
    }
  end

  @doc "Adds `user` to `project` with `role`, and their session conn."
  def join(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    %{user: user, conn: SessionHelpers.session_conn(conn, user)}
  end

  @doc "Turns the assistant on, as an instance with Apollo configured."
  def assistant_on(_context \\ %{}) do
    Mox.stub(Lightning.MockConfig, :apollo, fn
      :endpoint -> "http://localhost:4001"
      :ai_assistant_api_key -> "ai_assistant_api_key"
      key -> Lightning.Config.API.apollo(key)
    end)

    :ok
  end

  @doc "Turns the assistant off, as an instance with no Apollo configured."
  def assistant_off do
    Mox.stub(Lightning.MockConfig, :apollo, fn _key -> nil end)
    :ok
  end

  @doc "Refuses the project's AI allowance, and any other usage, as spent."
  def allowance_spent do
    Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
      %{type: :ai_usage}, _context ->
        {:error, :exceeds_limit, %Lightning.Extensions.Message{text: "spent"}}

      _action, _context ->
        {:error, :unknown_reason, %Lightning.Extensions.Message{text: "other"}}
    end)

    :ok
  end

  @doc "A run of `workflow`, started by a new trigger."
  def insert_run(workflow) do
    trigger = insert(:trigger, workflow: workflow)
    dataclip = insert(:dataclip)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: dataclip
      )

    insert(:run,
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: dataclip
    )
  end

  @doc "A step of `job` in `run`."
  def insert_step(run, job) do
    step = insert(:step, job: job)
    insert(:run_step, run: run, step: step)
    step
  end

  @doc "A timestamp as it appears in a JSON body."
  def json_time(at), do: at |> Jason.encode!() |> Jason.decode!()

  @doc "A session's `links.self`."
  def session_url(session),
    do: LightningWeb.Endpoint.url() <> "/api/ai_sessions/" <> session.id
end
