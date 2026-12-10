defmodule LightningWeb.API.CollectionDeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.RaceHelpers
  import Ecto.Query
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collections.Collection
  alias Lightning.Collections.Item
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

  defp items(collection_id),
    do: Repo.all(from i in Item, where: i.collection_id == ^collection_id)

  describe "deleting" do
    test "an owner or admin deletes a collection and every item in it, recorded as the actor",
         %{conn: conn} do
      for role <- [:owner, :admin] do
        user = insert(:user)
        project = insert(:project, project_users: [%{user: user, role: role}])
        collection = insert(:collection, project: project, name: "patients")
        insert(:collection_item, collection: collection, key: "k1")
        insert(:collection_item, collection: collection, key: "k2")
        kept = insert(:collection, project: project, name: "kept")
        insert(:collection_item, collection: kept, key: "k1")

        conn =
          conn |> with_pat(user) |> delete_collection(project.id, collection.id)

        assert conn.status == 204
        assert conn.resp_body == ""
        refute Repo.get(Collection, collection.id)
        assert items(collection.id) == []
        assert [_] = items(kept.id)

        assert [%{event: "deleted", actor_type: :user} = audit] =
                 audits(collection.id)

        assert audit.actor_id == user.id

        assert audit.changes.before == %{
                 "name" => "patients",
                 "project_id" => project.id
               }

        assert audit.changes.after == nil
      end
    end

    test "a service account with the scope deletes a collection in any project, recorded as the account",
         %{conn: conn} do
      {conn, account} = with_service_account(conn, ["collections:write"])
      collection = insert(:collection)

      conn = delete_collection(conn, collection.project_id, collection.id)

      assert conn.status == 204
      refute Repo.get(Collection, collection.id)

      assert [%{event: "deleted", actor_type: :service_account} = audit] =
               audits(collection.id)

      assert audit.actor_id == account.uuid
    end

    test "a superuser deletes a collection in a project they are not a member of",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      collection = insert(:collection)

      conn =
        conn
        |> with_pat(superuser)
        |> delete_collection(collection.project_id, collection.id)

      assert conn.status == 204
      refute Repo.get(Collection, collection.id)
      assert [%{event: "deleted"}] = audits(collection.id)
    end

    test "deleting the same collection twice answers 404 the second time",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["collections:write"])
      collection = insert(:collection)

      assert delete_collection(conn, collection.project_id, collection.id).status ==
               204

      conn
      |> delete_collection(collection.project_id, collection.id)
      |> assert_problem(404, :not_found, [])

      assert [_one] = audits(collection.id)
    end
  end

  describe "stale writes" do
    test "a collection another request deletes mid-delete answers 409 concurrent_edit",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["collections:write"])
      collection = insert(:collection)

      after_first_query("collections", collection.id, fn id ->
        Repo.query!("DELETE FROM collections WHERE id = $1", [id])
      end)

      conn
      |> delete_collection(collection.project_id, collection.id)
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.reload(collection)
      assert audits(collection.id) == []
    end
  end

  describe "who may reach it" do
    test "a caller the project refuses gets the same 403 for every id, and a permitted caller hears what is missing or malformed",
         %{conn: conn} do
      [owner, admin, editor, viewer, stranger, short_of_mfa] =
        insert_list(6, :user)

      superuser = insert(:user, role: :superuser)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin},
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer}
          ]
        )

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :owner}]
        )

      scheduled =
        insert(:project,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      elsewhere =
        insert(:collection,
          project:
            insert(:project, project_users: [%{user: owner, role: :owner}])
        )

      {service_account, _account} =
        with_service_account(conn, ["collections:write"])

      unknown = Ecto.UUID.generate()
      malformed_id = [not_a_uuid_entry(%{"path" => "id"})]

      refused =
        for {user, project} <- [
              {stranger, project},
              {editor, project},
              {viewer, project},
              {short_of_mfa, mfa_project},
              {stranger, scheduled}
            ],
            {project_id, id} <- [
              {project.id, insert(:collection, project: project).id},
              {project.id, unknown},
              {project.id, "not-a-uuid"},
              {project.id, elsewhere.id},
              {Ecto.UUID.generate(), unknown},
              {"not-a-uuid", unknown}
            ],
            do: {with_pat(conn, user), project_id, id, 403, :forbidden, []}

      permitted =
        for caller <- [
              with_pat(conn, owner),
              with_pat(conn, admin),
              with_pat(conn, superuser),
              service_account
            ],
            {id, status, code, entries} <- [
              {unknown, 404, :not_found, []},
              {elsewhere.id, 404, :not_found, []},
              {"not-a-uuid", 400, :invalid_parameter, malformed_id}
            ],
            do: {caller, project.id, id, status, code, entries}

      malformed_project = [not_a_uuid_entry(%{"path" => "project_id"})]

      unknown_project = [
        {with_pat(conn, owner), Ecto.UUID.generate(), unknown, 403, :forbidden,
         []},
        {with_pat(conn, superuser), Ecto.UUID.generate(), unknown, 404,
         :not_found, []},
        {service_account, Ecto.UUID.generate(), unknown, 404, :not_found, []},
        {with_pat(conn, owner), "not-a-uuid", unknown, 403, :forbidden, []},
        {with_pat(conn, superuser), "not-a-uuid", unknown, 400,
         :invalid_parameter, malformed_project},
        {service_account, "not-a-uuid", unknown, 400, :invalid_parameter,
         malformed_project}
      ]

      for {caller, project_id, id, status, code, entries} <-
            refused ++ permitted ++ unknown_project do
        caller
        |> delete_collection(project_id, id)
        |> assert_problem(status, code, entries)
      end

      assert Repo.get(Collection, elsewhere.id)
      assert audits(elsewhere.id) == []
    end

    test "an owner of a project scheduled for deletion gets 409", %{conn: conn} do
      user = insert(:user)

      project =
        insert(:project,
          project_users: [%{user: user, role: :owner}],
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      collection = insert(:collection, project: project)

      conn
      |> with_pat(user)
      |> delete_collection(project.id, collection.id)
      |> assert_problem(409, :scheduled_for_deletion, [])

      assert Repo.get(Collection, collection.id)
    end

    test "a service account without collections:write is refused as insufficient_scope",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])
      collection = insert(:collection)

      conn = delete_collection(conn, collection.project_id, collection.id)

      assert_problem(conn, 403, :insufficient_scope, [])
      assert Repo.get(Collection, collection.id)
    end
  end
end
