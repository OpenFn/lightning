defmodule LightningWeb.ExperimentChecks.Project.Support do
  @moduledoc """
  Shared black-box helpers for the PROJECT area's frozen checks.

  Everything here drives the API over HTTP, or sets up data with factories and
  schemas that exist at the base commit. Nothing reads or calls code a build
  might add.
  """
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Lightning.Factories

  @endpoint LightningWeb.Endpoint

  @missing_grant_scopes ["users:read"]

  # --- callers ---------------------------------------------------------------

  @doc "A fresh conn asking for JSON, with no credentials."
  def anon do
    build_conn()
    |> Plug.Conn.put_req_header("accept", "application/json")
  end

  @doc "A fresh conn bearing `user`'s personal access token."
  def pat(user) do
    anon()
    |> Plug.Conn.put_req_header(
      "authorization",
      "Bearer " <> Lightning.Accounts.generate_api_token(user)
    )
  end

  @doc "A fresh conn bearing a service account token carrying `scopes`."
  def service_account(scopes) do
    {conn, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(anon(), scopes)

    conn
  end

  @doc "A service account token without the `projects:write` grant."
  def service_account_without_grant,
    do: service_account(@missing_grant_scopes)

  @doc "A user who has set up MFA."
  def mfa_user(attrs \\ []) do
    user = insert(:user, Keyword.merge([mfa_enabled: true], attrs))
    insert(:user_totp, user: user)
    user
  end

  def superuser, do: insert(:user, role: :superuser)

  # --- requests --------------------------------------------------------------

  def json(conn, method, path, body) do
    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  def get_path(conn, path), do: get(conn, path)
  def delete_path(conn, path), do: delete(conn, path)

  # --- assertions ------------------------------------------------------------

  @doc """
  Asserts `conn` answered a problem document with `status` and `code`, and
  returns the decoded body.
  """
  def assert_problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status} #{code}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["status"] == status
    assert body["code"] == code
    body
  end

  @doc "Asserts a 422 `invalid` with an entry of `entry_code` at `pointer`."
  def assert_invalid_entry(conn, entry_code, pointer) do
    body = assert_problem(conn, 422, "invalid")

    assert Enum.any?(body["errors"] || [], fn entry ->
             entry["code"] == entry_code and entry["pointer"] == pointer
           end),
           "no #{entry_code} entry at #{pointer}: #{conn.resp_body}"

    body
  end

  @doc "Asserts a 403 `insufficient_scope` naming `projects:write`."
  def assert_insufficient_scope(conn, scope \\ "projects:write") do
    body = assert_problem(conn, 403, "insufficient_scope")
    assert body["scope"] == scope
    body
  end

  def json_body(conn, status) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  # --- data ------------------------------------------------------------------

  def project_with(members, attrs \\ []) do
    insert(
      :project,
      Keyword.merge(
        [
          project_users:
            Enum.map(members, fn {user, role} -> %{user: user, role: role} end)
        ],
        attrs
      )
    )
  end

  def scheduled_project_with(members) do
    project_with(members,
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
  end

  def sandbox_of(parent, members, attrs \\ []) do
    project_with(members, Keyword.merge([parent_id: parent.id], attrs))
  end

  def reload(struct), do: Lightning.Repo.reload!(struct)

  # --- cross-cutting scenarios ----------------------------------------------
  #
  # Each takes `request`, a function of (conn, project) that makes the story's
  # request against `project`, where `project` may also be `%{id: unknown}`.

  @doc """
  role.none: a caller who isn't a collaborator hears the same 403 `forbidden`
  for the project as for an id that names no project. Returns the project.
  """
  def check_role_none(request, attrs \\ []) do
    stranger = insert(:user)
    project = project_with([{insert(:user), :owner}], attrs)

    for target <- [project, %{id: Ecto.UUID.generate()}] do
      pat(stranger) |> request.(target) |> assert_problem(403, "forbidden")
    end

    project
  end

  @doc """
  auth.mfa_missing: on a project that requires MFA, a collaborator with
  `role` who hasn't set up MFA is refused 403 `forbidden`. Returns
  `{project, user}`.
  """
  def check_mfa_missing(request, role) do
    user = insert(:user, mfa_enabled: false)

    project =
      project_with([{user, role} | owner_unless(role)], requires_mfa: true)

    pat(user) |> request.(project) |> assert_problem(403, "forbidden")
    {project, user}
  end

  @doc """
  project.scheduled_for_deletion: a collaborator with `role` on a project
  scheduled for deletion hears 409 `scheduled_for_deletion`. Returns
  `{project, user}`.
  """
  def check_scheduled(request, role) do
    user = insert(:user)
    project = scheduled_project_with([{user, role} | owner_unless(role)])

    pat(user)
    |> request.(project)
    |> assert_problem(409, "scheduled_for_deletion")

    {project, user}
  end

  @doc """
  auth.missing_grant: a service account token without `projects:write` is
  refused 403 `insufficient_scope`, for an existing project and an unknown id
  alike. Returns the project.
  """
  def check_missing_grant(request) do
    project = project_with([{insert(:user), :owner}])

    for target <- [project, %{id: Ecto.UUID.generate()}] do
      service_account_without_grant()
      |> request.(target)
      |> assert_insufficient_scope()
    end

    project
  end

  defp owner_unless(:owner), do: []
  defp owner_unless(_role), do: [{insert(:user), :owner}]
end
