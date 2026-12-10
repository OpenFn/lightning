defmodule LightningWeb.ExperimentChecks.Collection.Collection05Test do
  @moduledoc """
  COLLECTION-05: Admin can rename a collection.

  Route: PUT /api/projects/:project_id/collections/:id on an existing id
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

  defp rename(conn, project_id, id, name) do
    send_json(conn, :put, "/api/projects/#{project_id}/collections/#{id}", %{
      "name" => name
    })
  end

  @tag story: "COLLECTION-05", line: "story"
  test "COLLECTION-05 story an admin renames a collection, keeping its items",
       %{conn: conn} do
    {admin, project} = member(:admin)
    collection = insert(:collection, project: project, name: "patients")
    insert(:collection_item, collection: collection, key: "k1", value: "v1")
    conn = pat(conn, admin)

    renamed = rename(conn, project.id, collection.id, "people")

    assert json_response(renamed, 200) == %{
             "data" => %{
               "id" => collection.id,
               "project_id" => project.id,
               "name" => "people"
             }
           }

    assert collection_row(collection.id) == %{name: "people", project_id: project.id}
    assert item_value(collection.id, "k1") == "v1"

    read = get(conn, "/collections/people/k1")
    assert %{"key" => "k1", "value" => "v1"} = json_response(read, 200)
  end

  @tag story: "COLLECTION-05", line: "cross:role.none"
  test "COLLECTION-05 cross:role.none a caller who is not a collaborator is refused 403 and the name is unchanged",
       %{conn: conn} do
    project = insert(:project)
    collection = insert(:collection, project: project, name: "patients")

    conn = conn |> pat(insert(:user)) |> rename(project.id, collection.id, "people")

    problem(conn, 403, "forbidden")
    assert collection_row(collection.id).name == "patients"
  end

  @tag story: "COLLECTION-05", line: "cross:auth.mfa_missing"
  test "COLLECTION-05 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {admin, project} = short_of_mfa(:admin)
    collection = insert(:collection, project: project, name: "patients")

    conn = conn |> pat(admin) |> rename(project.id, collection.id, "people")

    problem(conn, 403, "forbidden")
    assert collection_row(collection.id).name == "patients"
  end

  @tag story: "COLLECTION-05", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-05 cross:project.scheduled_for_deletion renaming in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {admin, project} = scheduled_member(:admin)
    collection = insert(:collection, project: project, name: "patients")

    conn = conn |> pat(admin) |> rename(project.id, collection.id, "people")

    problem(conn, 409, "scheduled_for_deletion")
    assert collection_row(collection.id).name == "patients"
  end

  @tag story: "COLLECTION-05", line: "cross:auth.missing_grant"
  test "COLLECTION-05 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    collection = insert(:collection, project: project, name: "patients")

    conn =
      conn
      |> service_account(["projects:write"])
      |> rename(project.id, collection.id, "people")

    body = problem(conn, 403, "insufficient_scope")
    assert scope_named?(body, "collections:write")
    assert [challenge] = get_resp_header(conn, "www-authenticate")
    assert challenge =~ ~s(error="insufficient_scope")
    assert collection_row(collection.id).name == "patients"
  end
end
