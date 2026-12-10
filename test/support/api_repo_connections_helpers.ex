defmodule LightningWeb.API.RepoConnectionsHelpers do
  @moduledoc false

  import Lightning.Factories
  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint LightningWeb.Endpoint

  @doc "A project with a member of `role` who has connected GitHub."
  def project_with(role, project_attrs \\ []) do
    user =
      insert(:user)
      |> Lightning.GithubHelpers.set_valid_github_oauth_token!()
      |> Lightning.Repo.reload!()

    project =
      insert(
        :project,
        [project_users: [%{user: user, role: role}]] ++ project_attrs
      )

    {project, user}
  end

  def as(conn, user) do
    conn
    |> put_req_header("accept", "application/json")
    |> LightningWeb.ConnHelpers.assign_bearer(user)
  end

  def connection_path(project_id),
    do: "/api/v3/projects/#{project_id}/repo_connection"

  def put_connection(conn, project_id, attributes) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      connection_path(project_id),
      Jason.encode!(%{
        "data" => %{"type" => "repo_connections", "attributes" => attributes}
      })
    )
  end

  def sync(conn, project_id, body \\ %{}) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(connection_path(project_id) <> "/syncs", Jason.encode!(body))
  end

  def connect_attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "github_installation_id" => "1234",
        "repo" => "someaccount/somerepo",
        "branch" => "main"
      },
      overrides
    )
  end
end
