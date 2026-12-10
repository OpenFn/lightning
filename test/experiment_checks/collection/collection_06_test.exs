defmodule LightningWeb.ExperimentChecks.Collection.Collection06Test do
  @moduledoc """
  COLLECTION-06: Admin can delete a collection.

  Route: DELETE /api/projects/:project_id/collections/:id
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

  defp delete_collection(conn, project_id, id) do
    delete(conn, "/api/projects/#{project_id}/collections/#{id}")
  end

  defp collection_with_items(project) do
    collection = insert(:collection, project: project)
    insert(:collection_item, collection: collection, key: "k1", value: "v1")
    insert(:collection_item, collection: collection, key: "k2", value: "v2")
    collection
  end

  @tag story: "COLLECTION-06", line: "story"
  test "COLLECTION-06 story an admin deletes a collection and it is gone", %{
    conn: conn
  } do
    {admin, project} = member(:admin)
    collection = collection_with_items(project)
    conn = pat(conn, admin)

    deleted = delete_collection(conn, project.id, collection.id)

    assert deleted.status == 204
    assert deleted.resp_body == ""
    assert collection_row(collection.id) == nil

    read = get(conn, "/api/projects/#{project.id}/collections/#{collection.id}")
    problem(read, 404, "not_found")
  end

  @tag story: "COLLECTION-06", line: "req:1"
  test "COLLECTION-06 req:1 deleting a collection removes all its items", %{
    conn: conn
  } do
    {admin, project} = member(:admin)
    collection = collection_with_items(project)
    kept = collection_with_items(project)
    conn = pat(conn, admin)

    deleted = delete_collection(conn, project.id, collection.id)

    assert deleted.status == 204
    assert item_count(collection.id) == 0
    assert item_count(kept.id) == 2

    problem(get(conn, "/collections/#{collection.name}/k1"), 404, "not_found")
  end

  @tag story: "COLLECTION-06", line: "cross:role.none"
  test "COLLECTION-06 cross:role.none a caller who is not a collaborator is refused 403 and nothing is deleted",
       %{conn: conn} do
    project = insert(:project)
    collection = collection_with_items(project)

    conn = conn |> pat(insert(:user)) |> delete_collection(project.id, collection.id)

    problem(conn, 403, "forbidden")
    assert collection_row(collection.id) != nil
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-06", line: "cross:auth.mfa_missing"
  test "COLLECTION-06 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {admin, project} = short_of_mfa(:admin)
    collection = collection_with_items(project)

    conn = conn |> pat(admin) |> delete_collection(project.id, collection.id)

    problem(conn, 403, "forbidden")
    assert collection_row(collection.id) != nil
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-06", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-06 cross:project.scheduled_for_deletion deleting in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {admin, project} = scheduled_member(:admin)
    collection = collection_with_items(project)

    conn = conn |> pat(admin) |> delete_collection(project.id, collection.id)

    problem(conn, 409, "scheduled_for_deletion")
    assert collection_row(collection.id) != nil
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-06", line: "cross:auth.missing_grant"
  test "COLLECTION-06 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope",
       %{conn: conn} do
    project = insert(:project)
    collection = collection_with_items(project)

    conn =
      conn
      |> service_account(["projects:write"])
      |> delete_collection(project.id, collection.id)

    body = problem(conn, 403, "insufficient_scope")
    assert scope_named?(body, "collections:write")
    assert [challenge] = get_resp_header(conn, "www-authenticate")
    assert challenge =~ ~s(error="insufficient_scope")
    assert collection_row(collection.id) != nil
    assert item_count(collection.id) == 2
  end
end
