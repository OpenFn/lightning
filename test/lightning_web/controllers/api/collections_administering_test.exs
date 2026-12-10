defmodule LightningWeb.API.CollectionsAdministeringTest do
  @moduledoc """
  Managing collections across every project: listing them all, and deleting
  one, as a superuser, the service account or a project's owner or admin.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts
  alias Lightning.Auditing.Audit
  alias Lightning.Collections

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp as(conn, user), do: assign_bearer(conn, Accounts.generate_api_token(user))

  defp project,
    do: insert(:project, project_users: [%{user: insert(:user), role: :owner}])

  describe "GET /api/collections" do
    test "a superuser lists the collections of every project, by name, with their project's name",
         %{conn: conn} do
      p1 = insert(:project, name: "alpha")
      p2 = insert(:project, name: "beta")
      b = insert(:collection, name: "bravo", project: p1)
      a = insert(:collection, name: "alpha", project: p2)

      body =
        conn
        |> as(insert(:user, role: :superuser))
        |> get(~p"/api/collections")
        |> json_response(200)

      assert body["data"] == [
               %{
                 "id" => a.id,
                 "project_id" => p2.id,
                 "name" => "alpha",
                 "byte_size_sum" => 0,
                 "project_name" => "beta"
               },
               %{
                 "id" => b.id,
                 "project_id" => p1.id,
                 "name" => "bravo",
                 "byte_size_sum" => 0,
                 "project_name" => "alpha"
               }
             ]

      assert body["links"]["next"] == nil
    end

    test "sorts by -name, and refuses a sort it doesn't offer", %{conn: conn} do
      p = project()
      insert(:collection, name: "a1", project: p)
      insert(:collection, name: "b1", project: p)
      conn = as(conn, insert(:user, role: :superuser))

      names =
        conn
        |> get(~p"/api/collections?sort=-name")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["name"])

      assert names == ["b1", "a1"]

      assert_problem(
        get(conn, ~p"/api/collections?sort=bogus"),
        400,
        :invalid_parameter,
        [
          %{
            "parameter" => "sort",
            "code" => "invalid",
            "detail" => "is not a field this list sorts by"
          }
        ]
      )
    end

    test "the service account with collections:write lists them; without it, insufficient_scope",
         %{conn: conn} do
      insert(:collection, project: project())

      {with_grant, _} = with_service_account(conn, ["collections:write"])

      assert [_] =
               with_grant
               |> get(~p"/api/collections")
               |> json_response(200)
               |> Map.fetch!("data")

      {without, _} = with_service_account(conn, ["projects:write"])

      assert_problem(
        get(without, ~p"/api/collections"),
        403,
        :insufficient_scope,
        []
      )
    end

    test "a person who isn't a superuser is forbidden, even a project owner", %{
      conn: conn
    } do
      owner = insert(:user)
      insert(:project, project_users: [%{user: owner, role: :owner}])

      assert_problem(
        conn |> as(owner) |> get(~p"/api/collections"),
        403,
        :forbidden,
        []
      )
    end
  end

  describe "DELETE /api/projects/:project_id/collections/:id" do
    test "a superuser who isn't a member deletes a collection and its items, audited",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      p = project()
      collection = insert(:collection, project: p)
      insert(:collection_item, collection: collection, key: "k", value: "v")

      conn =
        conn
        |> as(superuser)
        |> delete(~p"/api/projects/#{p.id}/collections/#{collection.id}")

      assert response(conn, 204) == ""
      refute Collections.get_collection_by_id(collection.id)

      assert %Audit{event: "deleted", actor_id: actor_id} =
               Repo.get_by(Audit, item_id: collection.id, event: "deleted")

      assert actor_id == superuser.id
    end

    test "a project admin may delete; an editor is forbidden", %{conn: conn} do
      admin = insert(:user)
      editor = insert(:user)

      p =
        insert(:project,
          project_users: [
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      collection = insert(:collection, project: p)
      path = ~p"/api/projects/#{p.id}/collections/#{collection.id}"

      assert_problem(conn |> as(editor) |> delete(path), 403, :forbidden, [])
      assert response(conn |> as(admin) |> delete(path), 204)
    end

    test "the service account with collections:write deletes it", %{conn: conn} do
      p = project()
      collection = insert(:collection, project: p)
      {conn, _} = with_service_account(conn, ["collections:write"])

      assert response(
               delete(
                 conn,
                 ~p"/api/projects/#{p.id}/collections/#{collection.id}"
               ),
               204
             )
    end

    test "a collection in another project is 404, and a malformed id 400", %{
      conn: conn
    } do
      p = project()
      elsewhere = insert(:collection, project: project())
      conn = as(conn, insert(:user, role: :superuser))

      assert_problem(
        delete(conn, ~p"/api/projects/#{p.id}/collections/#{elsewhere.id}"),
        404,
        :not_found,
        []
      )

      assert Collections.get_collection_by_id(elsewhere.id)

      assert_problem(
        delete(conn, ~p"/api/projects/#{p.id}/collections/nope"),
        400,
        :invalid_parameter,
        [
          %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
        ]
      )
    end

    test "a stranger is forbidden for an existing, unknown or malformed id", %{
      conn: conn
    } do
      p = project()
      collection = insert(:collection, project: p)
      stranger = insert(:user)

      for id <- [collection.id, Ecto.UUID.generate(), "nope"] do
        assert_problem(
          conn
          |> as(stranger)
          |> delete(~p"/api/projects/#{p.id}/collections/#{id}"),
          403,
          :forbidden,
          []
        )
      end

      assert Collections.get_collection_by_id(collection.id)
    end
  end
end
