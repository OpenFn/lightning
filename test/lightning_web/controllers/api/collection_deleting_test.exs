defmodule LightningWeb.API.CollectionDeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.RaceHelpers
  import Ecto.Query
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp with_pat(conn, user) do
    assign_bearer(conn, Lightning.Accounts.generate_api_token(user))
  end

  defp delete_collection(conn, project_id, id),
    do: delete(conn, ~p"/api/projects/#{project_id}/collections/#{id}")

  defp audits(collection_id) do
    Repo.all(
      from a in Lightning.Collections.Audit.base_query(),
        where: a.item_id == ^collection_id,
        order_by: a.inserted_at
    )
  end

  defp collection_with_items(project) do
    collection = insert(:collection, project: project, name: "patients")
    insert(:collection_item, collection: collection, key: "k1", value: "v1")
    insert(:collection_item, collection: collection, key: "k2", value: "v2")
    collection
  end

  defp item_count(collection_id) do
    Repo.aggregate(
      from(i in Lightning.Collections.Item,
        where: i.collection_id == ^collection_id
      ),
      :count
    )
  end

  describe "deleting a collection" do
    test "an owner or admin deletes it and every item in it, recorded as the actor",
         %{conn: conn} do
      for role <- [:owner, :admin] do
        user = insert(:user)
        project = insert(:project, project_users: [%{user: user, role: role}])
        collection = collection_with_items(project)

        conn =
          conn |> with_pat(user) |> delete_collection(project.id, collection.id)

        assert response(conn, 204) == ""
        refute Repo.get(Collection, collection.id)
        assert item_count(collection.id) == 0

        assert [%{event: "deleted", actor_type: :user} = audit] =
                 audits(collection.id)

        assert audit.actor_id == user.id
      end
    end

    test "a superuser who is not a member deletes it", %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      project = insert(:project)
      collection = collection_with_items(project)

      conn =
        conn
        |> with_pat(superuser)
        |> delete_collection(project.id, collection.id)

      assert response(conn, 204) == ""
      refute Repo.get(Collection, collection.id)
      assert item_count(collection.id) == 0
    end

    test "the service account deletes it with collections:write, recorded as the account",
         %{conn: conn} do
      {conn, account} = with_service_account(conn, ["collections:write"])
      project = insert(:project)
      collection = collection_with_items(project)

      conn = delete_collection(conn, project.id, collection.id)

      assert response(conn, 204) == ""
      refute Repo.get(Collection, collection.id)

      assert [%{event: "deleted", actor_type: :service_account} = audit] =
               audits(collection.id)

      assert audit.actor_id == account.uuid
    end

    test "leaves the project's other collections and their items", %{
      conn: conn
    } do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      collection = collection_with_items(project)
      other = insert(:collection, project: project, name: "visits")
      insert(:collection_item, collection: other, key: "k1", value: "kept")

      conn |> with_pat(user) |> delete_collection(project.id, collection.id)

      assert Repo.get(Collection, other.id)
      assert Collections.get(other, "k1").value == "kept"
    end

    test "frees the name for a new collection in the project", %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      collection = collection_with_items(project)
      conn = with_pat(conn, user)

      assert response(delete_collection(conn, project.id, collection.id), 204)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(
          ~p"/api/projects/#{project.id}/collections/#{Ecto.UUID.generate()}",
          Jason.encode!(%{"name" => "patients"})
        )

      assert json_response(conn, 201)["data"]["name"] == "patients"
    end
  end

  describe "who may delete it" do
    test "refuses every caller without permission with the same 403, whatever the id",
         %{conn: conn} do
      project = insert(:project)
      collection = collection_with_items(project)

      callers =
        for role <- [:viewer, :editor] do
          user = insert(:user)
          insert(:project_user, project: project, user: user, role: role)
          {role, user}
        end ++
          [{:none, insert(:user)}]

      for {who, user} <- callers,
          id <- [collection.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(user) |> delete_collection(project.id, id)

        assert conn.status == 403, "#{who} on #{id}: #{conn.resp_body}"
        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.get(Collection, collection.id)
      assert item_count(collection.id) == 2
    end

    test "refuses an admin who has not met the project's MFA requirement",
         %{conn: conn} do
      user = insert(:user, mfa_enabled: false)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :admin}]
        )

      collection = collection_with_items(project)

      for id <- [collection.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(user)
        |> delete_collection(project.id, id)
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.get(Collection, collection.id)
    end

    test "answers a permitted caller 404 for an unknown id and 400 for a malformed one",
         %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      conn = with_pat(conn, user)

      conn
      |> delete_collection(project.id, Ecto.UUID.generate())
      |> assert_problem(404, :not_found, [])

      conn
      |> delete_collection(project.id, "not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "a collection in another project counts as missing", %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      elsewhere = collection_with_items(insert(:project))

      conn
      |> with_pat(user)
      |> delete_collection(project.id, elsewhere.id)
      |> assert_problem(404, :not_found, [])

      assert Repo.get(Collection, elsewhere.id)
      assert item_count(elsewhere.id) == 2
    end

    test "a project scheduled for deletion answers 409 to its admin", %{
      conn: conn
    } do
      user = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
          project_users: [%{user: user, role: :admin}]
        )

      collection = collection_with_items(project)

      for id <- [collection.id, Ecto.UUID.generate()] do
        conn
        |> with_pat(user)
        |> delete_collection(project.id, id)
        |> assert_problem(409, :scheduled_for_deletion, [])
      end

      assert Repo.get(Collection, collection.id)
    end

    test "a service account token without collections:write is refused 403 insufficient_scope",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])
      project = insert(:project)
      collection = collection_with_items(project)

      for id <- [collection.id, Ecto.UUID.generate()] do
        body =
          conn
          |> delete_collection(project.id, id)
          |> assert_problem(403, :insufficient_scope, [])

        assert body["scope"] == "collections:write"
      end

      assert Repo.get(Collection, collection.id)
    end
  end

  describe "stale writes" do
    test "a collection another request deletes mid-delete answers 409 concurrent_edit",
         %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      collection = collection_with_items(project)

      after_first_query("collections", collection.id, fn id ->
        Repo.query!("DELETE FROM collections WHERE id = $1", [id])
      end)

      conn
      |> with_pat(user)
      |> delete_collection(project.id, collection.id)
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.reload(collection)
      assert audits(collection.id) == []
    end
  end
end
