defmodule LightningWeb.ExperimentChecks.Collection.Collection03Test do
  @moduledoc """
  COLLECTION-03: Viewer can read items from a collection.

  Routes: GET /collections/:name/:key and GET /collections/:name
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

  defp collection_with_item(project) do
    collection = insert(:collection, project: project)
    insert(:collection_item, collection: collection, key: "patient-001", value: "v1")
    collection
  end

  @tag story: "COLLECTION-03", line: "story"
  test "COLLECTION-03 story a viewer reads one item and streams the collection's items",
       %{conn: conn} do
    {viewer, project} = member(:viewer)
    collection = collection_with_item(project)
    conn = pat(conn, viewer)

    one = get(conn, "/collections/#{collection.name}/patient-001")

    assert %{
             "key" => "patient-001",
             "value" => "v1",
             "created" => created,
             "updated" => updated
           } = json_response(one, 200)

    assert {:ok, _, _} = DateTime.from_iso8601(created)
    assert {:ok, _, _} = DateTime.from_iso8601(updated)

    stream = get(conn, "/collections/#{collection.name}")

    assert %{"items" => [item], "cursor" => nil} = json_response(stream, 200)
    assert %{"key" => "patient-001", "value" => "v1"} = item
  end

  @tag story: "COLLECTION-03", line: "cross:role.none"
  test "COLLECTION-03 cross:role.none a caller who is not a collaborator hears 404",
       %{conn: conn} do
    collection = collection_with_item(insert(:project))
    conn = pat(conn, insert(:user))

    problem(get(conn, "/collections/#{collection.name}/patient-001"), 404, "not_found")
    problem(get(conn, "/collections/#{collection.name}"), 404, "not_found")
  end

  @tag story: "COLLECTION-03", line: "cross:auth.mfa_missing"
  test "COLLECTION-03 cross:auth.mfa_missing a viewer without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {viewer, project} = short_of_mfa(:viewer)
    collection = collection_with_item(project)
    conn = pat(conn, viewer)

    problem(get(conn, "/collections/#{collection.name}/patient-001"), 403, "forbidden")
    problem(get(conn, "/collections/#{collection.name}"), 403, "forbidden")
  end

  @tag story: "COLLECTION-03", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-03 cross:project.scheduled_for_deletion reading in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {viewer, project} = scheduled_member(:viewer)
    collection = collection_with_item(project)
    conn = pat(conn, viewer)

    problem(
      get(conn, "/collections/#{collection.name}/patient-001"),
      409,
      "scheduled_for_deletion"
    )

    problem(get(conn, "/collections/#{collection.name}"), 409, "scheduled_for_deletion")
  end

  @tag story: "COLLECTION-03", line: "cross:auth.missing_grant"
  test "COLLECTION-03 cross:auth.missing_grant a service account token is refused 401 invalid_token",
       %{conn: conn} do
    collection = collection_with_item(insert(:project))
    conn = service_account(conn, ["projects:write"])

    refused = get(conn, "/collections/#{collection.name}/patient-001")
    problem(refused, 401, "invalid_token")
    assert get_resp_header(refused, "www-authenticate") != []
  end
end
