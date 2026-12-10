defmodule LightningWeb.ExperimentChecks.Collection.Collection04Test do
  @moduledoc """
  COLLECTION-04: Editor can delete items from a collection.

  Routes: DELETE /collections/:name/:key and DELETE /collections/:name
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

  defp collection_with_items(project) do
    collection = insert(:collection, project: project)
    insert(:collection_item, collection: collection, key: "patient-001", value: "v1")
    insert(:collection_item, collection: collection, key: "patient-002", value: "v2")
    collection
  end

  @tag story: "COLLECTION-04", line: "story"
  test "COLLECTION-04 story an editor deletes an item from a collection", %{
    conn: conn
  } do
    {editor, project} = member(:editor)
    collection = collection_with_items(project)

    conn =
      conn |> pat(editor) |> delete("/collections/#{collection.name}/patient-001")

    assert json_response(conn, 200) == %{"key" => "patient-001", "deleted" => 1}
    assert item_value(collection.id, "patient-001") == nil
    assert item_value(collection.id, "patient-002") == "v2"
  end

  @tag story: "COLLECTION-04", line: "req:1"
  test "COLLECTION-04 req:1 deleting all items needs admin: an editor is refused 403, an admin deletes them",
       %{conn: conn} do
    editor = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        project_users: [%{user: editor, role: :editor}, %{user: admin, role: :admin}]
      )

    collection = collection_with_items(project)

    refused = conn |> pat(editor) |> delete("/collections/#{collection.name}")
    problem(refused, 403, "forbidden")
    assert item_count(collection.id) == 2

    done = conn |> pat(admin) |> delete("/collections/#{collection.name}")
    assert json_response(done, 200) == %{"key" => nil, "deleted" => 2}
    assert item_count(collection.id) == 0
  end

  @tag story: "COLLECTION-04", line: "req:2"
  test "COLLECTION-04 req:2 deleting a missing item is not an error", %{
    conn: conn
  } do
    {editor, project} = member(:editor)
    collection = collection_with_items(project)

    conn =
      conn |> pat(editor) |> delete("/collections/#{collection.name}/no-such-key")

    assert json_response(conn, 200) == %{"key" => "no-such-key", "deleted" => 0}
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-04", line: "cross:role.none"
  test "COLLECTION-04 cross:role.none a caller who is not a collaborator hears 404 and nothing is deleted",
       %{conn: conn} do
    collection = collection_with_items(insert(:project))

    conn =
      conn |> pat(insert(:user)) |> delete("/collections/#{collection.name}/patient-001")

    problem(conn, 404, "not_found")
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-04", line: "cross:auth.mfa_missing"
  test "COLLECTION-04 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {editor, project} = short_of_mfa(:editor)
    collection = collection_with_items(project)

    conn =
      conn |> pat(editor) |> delete("/collections/#{collection.name}/patient-001")

    problem(conn, 403, "forbidden")
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-04", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-04 cross:project.scheduled_for_deletion deleting in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {editor, project} = scheduled_member(:editor)
    collection = collection_with_items(project)

    conn =
      conn |> pat(editor) |> delete("/collections/#{collection.name}/patient-001")

    problem(conn, 409, "scheduled_for_deletion")
    assert item_count(collection.id) == 2
  end

  @tag story: "COLLECTION-04", line: "cross:auth.missing_grant"
  test "COLLECTION-04 cross:auth.missing_grant a service account token is refused 401 invalid_token",
       %{conn: conn} do
    collection = collection_with_items(insert(:project))

    conn =
      conn
      |> service_account(["projects:write"])
      |> delete("/collections/#{collection.name}/patient-001")

    problem(conn, 401, "invalid_token")
    assert get_resp_header(conn, "www-authenticate") != []
    assert item_count(collection.id) == 2
  end
end
