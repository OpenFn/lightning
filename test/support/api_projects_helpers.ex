defmodule LightningWeb.ApiProjectsHelpers do
  @moduledoc false
  use LightningWeb, :verified_routes

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers, only: [not_a_uuid_entry: 1]
  import LightningWeb.API.SpecHelpers, only: [assert_spec_response: 2]
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Phoenix.ConnTest, only: [patch: 3, post: 3, put: 3]
  import Plug.Conn, only: [put_req_header: 3]

  @endpoint LightningWeb.Endpoint

  @doc """
  `POST /api/projects` with `attributes` in a resource document, for the
  `2026-12-01` version.
  """
  def post_project(conn, attributes),
    do: post_project_document(conn, document(attributes))

  @doc "`POST /api/projects` with `body` as it is, for `2026-12-01`."
  def post_project_document(conn, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("lightning-api-version", "2026-12-01")
    |> post(~p"/api/projects", Jason.encode!(body))
  end

  @doc """
  `PUT /api/projects/:id` with `attributes` in a resource document, and
  `meta` when given, for `2026-12-01`.
  """
  def put_project_attributes(conn, id, attributes, meta \\ nil),
    do: put_project_document(conn, id, document(attributes, meta))

  @doc "`PUT /api/projects/:id` with `body` as it is, for `2026-12-01`."
  def put_project_document(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("lightning-api-version", "2026-12-01")
    |> put(~p"/api/projects/#{id}", Jason.encode!(body))
  end

  @doc """
  One of a project's settings routes at `2026-12-01`, `setting` being
  `:patch` for `PATCH /api/projects/:id`, or `:data_retention` or
  `:support_access` for the `PUT` under it, with `attributes` in a resource
  document, or `body` as it is when it isn't a map of attributes. Every
  answer is held to the spec.
  """
  def change_setting(conn, setting, id, attributes) when is_map(attributes),
    do: send_setting(conn, setting, id, document(attributes))

  def send_setting(conn, setting, id, body) do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("lightning-api-version", "2026-12-01")
      |> setting_request(setting, id, Jason.encode!(body))

    assert_spec_response(conn, conn.status)
    conn
  end

  defp setting_request(conn, :patch, id, body),
    do: patch(conn, ~p"/api/projects/#{id}", body)

  defp setting_request(conn, :data_retention, id, body),
    do: put(conn, ~p"/api/projects/#{id}/data_retention", body)

  defp setting_request(conn, :support_access, id, body),
    do: put(conn, ~p"/api/projects/#{id}/support_access", body)

  @doc """
  Who may not change a project's settings, each with an id and the answer it
  gets: an editor, a viewer, support staff the project lets in, a stranger
  and an admin short of the project's MFA get the same 403 for the project,
  an id no project has and one that isn't a UUID. A superuser who isn't a
  member gets 403 for the project, but may learn which projects exist, so
  hears 404 and 400 for the others. Returns the projects too, to check
  nothing was written.
  """
  def settings_refusals do
    [editor, viewer, short_of_mfa, stranger] = insert_list(4, :user)
    support = insert(:user, support_user: true)
    superuser = insert(:user, role: :superuser)

    project =
      insert(:project,
        allow_support_access: true,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :admin}]
      )

    unknown = Ecto.UUID.generate()
    forbidden = {403, :forbidden, []}

    refused =
      for {user, refused_on} <- [
            {editor, project},
            {viewer, project},
            {support, project},
            {stranger, project},
            {short_of_mfa, mfa_project}
          ],
          id <- [refused_on.id, unknown, "not-a-uuid"],
          do: {user, id, forbidden}

    superuser_rows = [
      {superuser, project.id, forbidden},
      {superuser, unknown, {404, :not_found, []}},
      {superuser, "not-a-uuid",
       {400, :invalid_parameter, [not_a_uuid_entry(%{"path" => "id"})]}}
    ]

    {[project, mfa_project], refused ++ superuser_rows}
  end

  @doc """
  Every setting `PUT /api/projects/:id` requires, as a new project's
  defaults, with `overrides` merged over them.
  """
  def settings(overrides \\ %{}) do
    Map.merge(
      %{
        "name" => "acme",
        "description" => nil,
        "concurrency" => nil,
        "retention_policy" => "retain_all",
        "history_retention_period" => nil,
        "dataclip_retention_period" => nil,
        "allow_support_access" => false
      },
      overrides
    )
  end

  @doc "A projects resource document."
  def document(attributes, meta \\ nil) do
    data = %{"data" => %{"type" => "projects", "attributes" => attributes}}
    if meta, do: Map.put(data, "meta", meta), else: data
  end

  def with_pat(conn, user) do
    assign_bearer(conn, Lightning.Accounts.generate_api_token(user))
  end

  def members_of(project_id) do
    from(pu in Lightning.Projects.ProjectUser,
      join: u in assoc(pu, :user),
      where: pu.project_id == ^project_id,
      select: {u.email, pu.role}
    )
    |> Lightning.Repo.all()
    |> Enum.sort()
  end

  def four_members do
    for role <- ~w(owner admin editor viewer) do
      %{"email" => insert(:user).email, "role" => role}
    end
  end

  def scheduled_project(project_users \\ []) do
    insert(:project,
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
      project_users: project_users
    )
  end
end
