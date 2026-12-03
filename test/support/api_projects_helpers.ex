defmodule LightningWeb.ApiProjectsHelpers do
  @moduledoc false
  use LightningWeb, :verified_routes

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Phoenix.ConnTest, only: [post: 3, put: 3]
  import Plug.Conn, only: [put_req_header: 3]

  @endpoint LightningWeb.Endpoint

  def put_project(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(~p"/api/projects/#{id}", Jason.encode!(body))
  end

  @doc "`POST /api/v3/projects` with `attributes` in a resource document."
  def post_v3_project(conn, attributes),
    do: post_v3_document(conn, document(attributes))

  @doc "`POST /api/v3/projects` with `body` as it is."
  def post_v3_document(conn, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v3/projects", Jason.encode!(body))
  end

  @doc """
  `PUT /api/v3/projects/:id` with `attributes` in a resource document, and
  `meta` when given.
  """
  def put_v3_project(conn, id, attributes, meta \\ nil),
    do: put_v3_document(conn, id, document(attributes, meta))

  @doc "`PUT /api/v3/projects/:id` with `body` as it is."
  def put_v3_document(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(~p"/api/v3/projects/#{id}", Jason.encode!(body))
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

  def sorted_members(response) do
    response["data"]["attributes"]["members"]
    |> Enum.sort_by(& &1["email"])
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
