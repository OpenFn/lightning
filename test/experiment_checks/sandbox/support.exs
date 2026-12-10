defmodule LightningWeb.ExperimentChecks.Sandbox.Support do
  @moduledoc """
  Shared helpers for the frozen SANDBOX checks. Everything here drives the API
  over HTTP or sets up data with factories and Repo inserts of schemas that
  exist at the base commit, so it compiles against any build.
  """
  import Ecto.Query
  import Lightning.Factories
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]

  alias Lightning.Projects.Project
  alias Lightning.Repo

  @endpoint LightningWeb.Endpoint

  # -- callers --------------------------------------------------------------

  @doc "A fresh conn bearing `user`'s personal access token."
  def pat(user) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header(
      "authorization",
      "Bearer " <> Lightning.Accounts.generate_api_token(user)
    )
  end

  @doc """
  A fresh conn bearing a live service account token whose scopes don't
  include `projects:write`.
  """
  def token_without_projects_grant do
    {conn, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(
        build_conn() |> put_req_header("accept", "application/json"),
        ["users:read"]
      )

    conn
  end

  @doc "A fresh conn bearing a service account token with `projects:write`."
  def service_account_with_projects_grant do
    {conn, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(
        build_conn() |> put_req_header("accept", "application/json"),
        ["projects:write"]
      )

    conn
  end

  # -- data -----------------------------------------------------------------

  @doc "A new user, added to `project` with `role`."
  def member(project, role, user_attrs \\ []) do
    user = insert(:user, user_attrs)
    insert(:project_user, project: project, user: user, role: role)
    user
  end

  @doc "Adds an existing `user` to `project` with `role`."
  def add_member(project, user, role) do
    insert(:project_user, project: project, user: user, role: role)
    user
  end

  @doc "A root project with an owner, returned as `{project, owner}`."
  def root_project(attrs \\ []) do
    project = insert(:project, attrs)
    owner = member(project, :owner)
    {project, owner}
  end

  @doc "A sandbox of `parent`, inserted directly."
  def sandbox_of(parent, attrs \\ []) do
    insert(
      :project,
      Keyword.merge(
        [
          parent_id: parent.id,
          env: "sandbox-#{System.unique_integer([:positive])}"
        ],
        attrs
      )
    )
  end

  @doc "A workflow with a webhook trigger, a job and an edge in `project`."
  def workflow_in(project, name) do
    insert(:simple_workflow, project: project, name: name)
  end

  def now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  def schedule_deletion!(project) do
    project
    |> Ecto.Changeset.change(scheduled_deletion: now())
    |> Repo.update!()
  end

  def reload_project(id), do: Repo.get!(Project, id)

  def children_of(parent_id) do
    Repo.all(from p in Project, where: p.parent_id == ^parent_id)
  end

  def workflow_names(project_id) do
    Repo.all(
      from w in Lightning.Workflows.Workflow,
        where: w.project_id == ^project_id and is_nil(w.deleted_at),
        select: w.name
    )
    |> Enum.sort()
  end

  # -- requests -------------------------------------------------------------

  def put_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(path, Jason.encode!(body))
  end

  def post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  def patch_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> patch(path, Jason.encode!(body))
  end

  def do_delete(conn, path), do: delete(conn, path)

  def do_get(conn, path), do: get(conn, path)

  @doc "`PUT /api/projects/:project_id/sandboxes/:id`."
  def create_sandbox(conn, parent_id, sandbox_id, body) do
    put_json(conn, "/api/projects/#{parent_id}/sandboxes/#{sandbox_id}", body)
  end

  def new_id, do: Ecto.UUID.generate()

  # -- answers --------------------------------------------------------------

  def body(conn), do: Jason.decode!(conn.resp_body)

  @doc """
  Asserts the answer is a problem document with `status` and `code`, and
  returns its body.
  """
  def assert_problem!(conn, status, code) do
    import ExUnit.Assertions

    assert conn.status == status,
           "expected #{status} #{code}, got #{conn.status}: #{conn.resp_body}"

    body = body(conn)
    assert body["status"] == status
    assert body["code"] == code
    body
  end

  @doc "Asserts a 403 `insufficient_scope` naming `projects:write`."
  def assert_missing_projects_grant!(conn) do
    import ExUnit.Assertions
    body = assert_problem!(conn, 403, "insufficient_scope")
    assert body["scope"] == "projects:write"

    assert get_resp_header(conn, "www-authenticate") == [
             ~s(Bearer error="insufficient_scope", scope="projects:write")
           ]

    body
  end
end
