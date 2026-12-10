defmodule LightningWeb.API.Collections.DeletingTest do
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

  defp items(collection_id) do
    Repo.all(from i in Item, where: i.collection_id == ^collection_id)
  end

  describe "deleting" do
    test "an owner, an admin, a superuser or the service account deletes the collection and every item in it, recorded as the actor",
         %{conn: conn} do
      [owner, admin] = insert_list(2, :user)
      superuser = insert(:user, role: :superuser)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      {service_account, account} =
        with_service_account(conn, ["collections:write"])

      for {caller, actor_id, actor_type} <- [
            {with_pat(conn, owner), owner.id, :user},
            {with_pat(conn, admin), admin.id, :user},
            {with_pat(conn, superuser), superuser.id, :user},
            {service_account, account.uuid, :service_account}
          ] do
        collection = insert(:collection, project: project)

        for key <- ["a", "b"] do
          insert(:collection_item, collection: collection, key: key)
        end

        sibling = insert(:collection, project: project)
        insert(:collection_item, collection: sibling, key: "kept")

        response = delete_collection(caller, project.id, collection.id)

        assert response.status == 204
        assert response.resp_body == ""
        refute Repo.reload(collection)
        assert items(collection.id) == []
        assert [%{key: "kept"}] = items(sibling.id)

        assert [
                 %{
                   event: "deleted",
                   actor_id: ^actor_id,
                   actor_type: ^actor_type,
                   changes: %{before: before, after: nil}
                 }
               ] = audits(collection.id)

        assert before == %{
                 "name" => collection.name,
                 "project_id" => project.id
               }
      end
    end

    test "deleting a collection another request deleted mid-delete answers 409 concurrent_edit",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["collections:write"])
      project = insert(:project)
      collection = insert(:collection, project: project)

      after_first_query("collections", collection.id, fn id ->
        Repo.query!("DELETE FROM collections WHERE id = $1", [id])
      end)

      conn
      |> delete_collection(project.id, collection.id)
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

      elsewhere = insert(:collection)

      {service_account, _account} =
        with_service_account(conn, ["collections:write"])

      unknown = Ecto.UUID.generate()
      malformed_id = [not_a_uuid_entry(%{"path" => "id"})]

      refused =
        for {user, project} <- [
              {stranger, project},
              {editor, project},
              {viewer, project},
              {short_of_mfa, mfa_project}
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

      unknown_project =
        for {caller, status, code, entries} <- [
              {with_pat(conn, owner), 403, :forbidden, []},
              {with_pat(conn, superuser), 404, :not_found, []},
              {service_account, 404, :not_found, []},
              {with_pat(conn, superuser), 400, :invalid_parameter,
               [not_a_uuid_entry(%{"path" => "project_id"})]}
            ] do
          project_id =
            if status == 400, do: "not-a-uuid", else: Ecto.UUID.generate()

          {caller, project_id, unknown, status, code, entries}
        end

      for {caller, project_id, id, status, code, entries} <-
            refused ++ permitted ++ unknown_project do
        caller
        |> delete_collection(project_id, id)
        |> assert_problem(status, code, entries)
      end

      assert Repo.reload(elsewhere)
      assert audits(elsewhere.id) == []
    end

    test "an owner of a project scheduled for deletion gets 409, deleting nothing",
         %{conn: conn} do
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

      assert Repo.reload(collection)
    end
  end
end
