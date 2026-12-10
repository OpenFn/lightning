defmodule LightningWeb.WorkflowStoriesHelpers do
  @moduledoc false
  import Lightning.Factories
  import Plug.Conn

  @doc "A conn sending and accepting JSON, as `user` with a personal token."
  def as(conn, user) do
    token = Lightning.Accounts.generate_api_token(user)

    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  @doc "A user holding `role` on `project`."
  def member(project, role, attrs \\ %{}) do
    user = insert(:user, attrs)
    insert(:project_user, project: project, user: user, role: role)
    user
  end

  def workflow_in(project, attrs \\ []) do
    :simple_workflow
    |> insert(Keyword.merge([project: project], attrs))
    |> Lightning.Repo.preload([:jobs, :triggers, :edges])
  end
end
