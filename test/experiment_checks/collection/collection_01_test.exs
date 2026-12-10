defmodule LightningWeb.ExperimentChecks.Collection.Collection01Test do
  @moduledoc """
  COLLECTION-01: Admin can create a collection in a project.

  Route: PUT /api/projects/:project_id/collections/:id
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories

  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp pat(conn, user) do
    put_req_header(
      conn,
      "authorization",
      "Bearer " <> Lightning.Accounts.generate_api_token(user)
    )
  end

  defp bearer(conn, token),
    do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp member(role, project_attrs \\ []) do
    user = insert(:user)

    project =
      insert(
        :project,
        Keyword.merge(project_attrs, project_users: [%{user: user, role: role}])
      )

    {user, project}
  end

  defp short_of_mfa(role) do
    user = insert(:user, mfa_enabled: false)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: user, role: role}]
      )

    {user, project}
  end

  defp scheduled_member(role) do
    member(role,
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
  end

  defp service_account(conn, scopes) do
    {conn, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(conn, scopes)

    conn
  end

  defp send_json(conn, method, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  defp problem(conn, status, code) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    body = Jason.decode!(conn.resp_body)
    assert body["code"] == code
    assert body["status"] == status
    body
  end

  defp scope_named?(body, scope) do
    case body["scope"] do
      s when is_binary(s) -> scope in String.split(s, " ")
      l when is_list(l) -> scope in l
      _ -> false
    end
  end

  defp collection_row(id) do
    Repo.one(
      from c in "collections",
        where: c.id == type(^id, Ecto.UUID),
        select: %{name: c.name, project_id: type(c.project_id, Ecto.UUID)}
    )
  end

  defp item_count(collection_id) do
    Repo.one(
      from i in "collection_items",
        where: i.collection_id == type(^collection_id, Ecto.UUID),
        select: count()
    )
  end

  defp item_value(collection_id, key) do
    Repo.one(
      from i in "collection_items",
        where:
          i.collection_id == type(^collection_id, Ecto.UUID) and i.key == ^key,
        select: i.value
    )
  end

  defp create(conn, project_id, id, name) do
    send_json(conn, :put, "/api/projects/#{project_id}/collections/#{id}", %{
      "name" => name
    })
  end

  @tag story: "COLLECTION-01", line: "story"
  test "COLLECTION-01 story an admin creates a collection in a project under the path id",
       %{conn: conn} do
    {admin, project} = member(:admin)
    id = Ecto.UUID.generate()

    conn = conn |> pat(admin) |> create(project.id, id, "patients")

    assert json_response(conn, 201) == %{
             "data" => %{
               "id" => id,
               "project_id" => project.id,
               "name" => "patients"
             }
           }

    assert collection_row(id) == %{name: "patients", project_id: project.id}
  end

  @tag story: "COLLECTION-01", line: "req:1"
  test "COLLECTION-01 req:1 names are unique within the project, but may repeat across projects",
       %{conn: conn} do
    {admin, project} = member(:admin)
    insert(:collection, project: project, name: "patients")
    id = Ecto.UUID.generate()

    taken = conn |> pat(admin) |> create(project.id, id, "patients")

    body = problem(taken, 422, "invalid")

    assert Enum.any?(
             body["errors"] || [],
             &(&1["pointer"] == "#/name" and &1["code"] == "taken")
           )

    assert collection_row(id) == nil

    other = insert(:project, project_users: [%{user: admin, role: :admin}])
    other_id = Ecto.UUID.generate()

    conn = conn |> pat(admin) |> create(other.id, other_id, "patients")

    assert json_response(conn, 201)["data"]["name"] == "patients"
  end

  @tag story: "COLLECTION-01", line: "cross:role.none"
  test "COLLECTION-01 cross:role.none a caller who is not a collaborator is refused 403 and nothing is created",
       %{conn: conn} do
    project = insert(:project)
    stranger = insert(:user)
    id = Ecto.UUID.generate()

    conn = conn |> pat(stranger) |> create(project.id, id, "patients")

    problem(conn, 403, "forbidden")
    assert collection_row(id) == nil
  end

  @tag story: "COLLECTION-01", line: "cross:auth.mfa_missing"
  test "COLLECTION-01 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {admin, project} = short_of_mfa(:admin)
    id = Ecto.UUID.generate()

    conn = conn |> pat(admin) |> create(project.id, id, "patients")

    problem(conn, 403, "forbidden")
    assert collection_row(id) == nil
  end

  @tag story: "COLLECTION-01", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-01 cross:project.scheduled_for_deletion creating in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {admin, project} = scheduled_member(:admin)
    id = Ecto.UUID.generate()

    conn = conn |> pat(admin) |> create(project.id, id, "patients")

    problem(conn, 409, "scheduled_for_deletion")
    assert collection_row(id) == nil
  end

  @tag story: "COLLECTION-01", line: "cross:auth.missing_grant"
  test "COLLECTION-01 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    id = Ecto.UUID.generate()

    conn =
      conn
      |> service_account(["projects:write"])
      |> create(project.id, id, "patients")

    body = problem(conn, 403, "insufficient_scope")
    assert scope_named?(body, "collections:write")

    assert [challenge] = get_resp_header(conn, "www-authenticate")
    assert challenge =~ ~s(error="insufficient_scope")
    assert challenge =~ "collections:write"
    assert collection_row(id) == nil
  end
end
