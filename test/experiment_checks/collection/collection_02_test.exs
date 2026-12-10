defmodule LightningWeb.ExperimentChecks.Collection.Collection02Test do
  @moduledoc """
  COLLECTION-02: Editor can write items to a collection.

  Routes: PUT /collections/:name/:key and POST /collections/:name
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

  defp run_token(project) do
    workflow = insert(:simple_workflow, project: project)

    workorder =
      insert(:workorder, workflow: workflow, dataclip: insert(:dataclip))

    run =
      insert(:run,
        work_order: workorder,
        dataclip: workorder.dataclip,
        starting_trigger: hd(workflow.triggers)
      )

    Lightning.Workers.generate_run_token(run)
  end

  defp put_item(conn, name, key, value) do
    send_json(conn, :put, "/collections/#{name}/#{key}", %{"value" => value})
  end

  @tag story: "COLLECTION-02", line: "story"
  test "COLLECTION-02 story an editor writes an item to a collection", %{
    conn: conn
  } do
    {editor, project} = member(:editor)
    collection = insert(:collection, project: project)

    conn =
      conn
      |> pat(editor)
      |> put_item(collection.name, "patient-001", ~s({"age": 42}))

    assert json_response(conn, 200) == %{"upserted" => 1, "error" => nil}
    assert item_value(collection.id, "patient-001") == ~s({"age": 42})
  end

  @tag story: "COLLECTION-02", line: "req:1"
  test "COLLECTION-02 req:1 an editor writes a single item or a batch of items",
       %{conn: conn} do
    {editor, project} = member(:editor)
    collection = insert(:collection, project: project)
    conn = pat(conn, editor)

    single = put_item(conn, collection.name, "one", "v1")
    assert json_response(single, 200) == %{"upserted" => 1, "error" => nil}

    batch =
      send_json(conn, :post, "/collections/#{collection.name}", %{
        "items" => [
          %{"key" => "two", "value" => "v2"},
          %{"key" => "three", "value" => "v3"},
          %{"key" => "one", "value" => "v1-again"}
        ]
      })

    assert json_response(batch, 200) == %{"upserted" => 3, "error" => nil}
    assert item_count(collection.id) == 3
    assert item_value(collection.id, "one") == "v1-again"
    assert item_value(collection.id, "two") == "v2"
    assert item_value(collection.id, "three") == "v3"
  end

  @tag story: "COLLECTION-02", line: "req:2"
  test "COLLECTION-02 req:2 a run reads and writes its own project's collections, and not another project's",
       %{conn: conn} do
    project = insert(:project)
    collection = insert(:collection, project: project)
    conn = bearer(conn, run_token(project))

    written = put_item(conn, collection.name, "from-run", "run-value")
    assert json_response(written, 200) == %{"upserted" => 1, "error" => nil}

    read = get(conn, "/collections/#{collection.name}/from-run")
    assert %{"key" => "from-run", "value" => "run-value"} = json_response(read, 200)

    elsewhere = insert(:collection, project: insert(:project))

    refused = put_item(conn, elsewhere.name, "from-run", "run-value")
    problem(refused, 404, "not_found")
    assert item_count(elsewhere.id) == 0

    refused_read = get(conn, "/collections/#{elsewhere.name}")
    problem(refused_read, 404, "not_found")
  end

  @tag story: "COLLECTION-02", line: "cross:role.none"
  test "COLLECTION-02 cross:role.none a caller who is not a collaborator hears 404 and nothing is written",
       %{conn: conn} do
    collection = insert(:collection, project: insert(:project))
    stranger = insert(:user)

    conn = conn |> pat(stranger) |> put_item(collection.name, "k", "v")

    problem(conn, 404, "not_found")
    assert item_count(collection.id) == 0
  end

  @tag story: "COLLECTION-02", line: "cross:auth.mfa_missing"
  test "COLLECTION-02 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused 403",
       %{conn: conn} do
    {editor, project} = short_of_mfa(:editor)
    collection = insert(:collection, project: project)

    conn = conn |> pat(editor) |> put_item(collection.name, "k", "v")

    problem(conn, 403, "forbidden")
    assert item_count(collection.id) == 0
  end

  @tag story: "COLLECTION-02", line: "cross:project.scheduled_for_deletion"
  test "COLLECTION-02 cross:project.scheduled_for_deletion writing in a project scheduled for deletion answers 409",
       %{conn: conn} do
    {editor, project} = scheduled_member(:editor)
    collection = insert(:collection, project: project)

    conn = conn |> pat(editor) |> put_item(collection.name, "k", "v")

    problem(conn, 409, "scheduled_for_deletion")
    assert item_count(collection.id) == 0
  end

  @tag story: "COLLECTION-02", line: "cross:auth.missing_grant"
  test "COLLECTION-02 cross:auth.missing_grant a service account token is refused 401 invalid_token",
       %{conn: conn} do
    collection = insert(:collection, project: insert(:project))

    conn =
      conn
      |> service_account(["projects:write"])
      |> put_item(collection.name, "k", "v")

    problem(conn, 401, "invalid_token")
    assert get_resp_header(conn, "www-authenticate") != []
    assert item_count(collection.id) == 0
  end
end
