defmodule LightningWeb.ApiAiSessionHelpers do
  @moduledoc """
  Setup for the AI assistant's session routes: an instance with the assistant
  configured, and a project member calling with a session token.
  """
  import Lightning.Factories
  import LightningWeb.API.SessionHelpers

  @doc "Configures the assistant, so the routes are offered."
  def assistant_on(_context) do
    Lightning.AiAssistantHelpers.stub_online()

    Mox.stub(Lightning.MockConfig, :apollo, fn
      :endpoint -> "http://localhost:4001"
      :ai_assistant_api_key -> "ai_assistant_api_key"
      key -> Lightning.Config.API.apollo(key)
    end)

    :ok
  end

  @doc """
  A project with a workflow and job, and a `role` member signed in with a
  session token as `conn`.
  """
  def member_with_session(conn, role) do
    user = insert(:user)
    project = insert(:project, project_users: [%{user_id: user.id, role: role}])
    workflow = insert(:workflow, project: project, name: "Intake")

    job =
      insert(:job,
        workflow: workflow,
        name: "Map patients",
        body: "fn(state => state)"
      )

    %{
      conn: session_conn(conn, user),
      user: user,
      project: project,
      workflow: workflow,
      job: job
    }
  end

  @doc "The ISO 8601 form the API writes a timestamp in."
  def iso(%DateTime{} = at),
    do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  def iso(%NaiveDateTime{} = at),
    do: at |> DateTime.from_naive!("Etc/UTC") |> iso()
end
