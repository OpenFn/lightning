defmodule LightningWeb.API.CollectionStoriesTest do
  @moduledoc """
  One test per promise each role makes about collections: who may create,
  rename and delete a collection, and who may read, write and delete its
  items, with a personal access token or a run token.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCollectionsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(role) do
    user = insert(:user)
    project = insert(:project, project_users: [%{user: user, role: role}])
    {user, project}
  end

  defp as(conn, user),
    do: assign_bearer(conn, Lightning.Accounts.generate_api_token(user))

  defp put_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(path, Jason.encode!(body))
  end

  defp post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  describe "an admin creating a collection" do
    test "creates it in the project", %{conn: conn} do
      {user, project} = member(:admin)
      id = Ecto.UUID.generate()

      conn =
        conn
        |> as(user)
        |> put_json(~p"/api/projects/#{project.id}/collections/#{id}", %{
          "name" => "patients"
        })

      assert json_response(conn, 201) == %{
               "data" => %{
                 "id" => id,
                 "project_id" => project.id,
                 "name" => "patients"
               }
             }
    end

    test "names are unique within the project, not across projects", %{
      conn: conn
    } do
      {user, project} = member(:admin)
      insert(:collection, project: project, name: "patients")
      insert(:collection, name: "visits")
      conn = as(conn, user)

      conn
      |> put_json(
        ~p"/api/projects/#{project.id}/collections/#{Ecto.UUID.generate()}",
        %{"name" => "patients"}
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "taken",
          "detail" => "A collection with this name already exists"
        }
      ])

      assert json_response(
               put_json(
                 conn,
                 ~p"/api/projects/#{project.id}/collections/#{Ecto.UUID.generate()}",
                 %{"name" => "visits"}
               ),
               201
             )
    end

    test "an editor or viewer is refused 403 forbidden", %{conn: conn} do
      for role <- [:editor, :viewer] do
        {user, project} = member(role)
        id = Ecto.UUID.generate()

        conn
        |> as(user)
        |> put_json(~p"/api/projects/#{project.id}/collections/#{id}", %{
          "name" => "patients"
        })
        |> assert_problem(403, :forbidden, [])

        refute Repo.get(Collection, id)
      end
    end
  end

  describe "an admin renaming a collection" do
    test "renames it and keeps its items", %{conn: conn} do
      {user, project} = member(:admin)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "k", value: "v")

      conn =
        conn
        |> as(user)
        |> put_json(
          ~p"/api/projects/#{project.id}/collections/#{collection.id}",
          %{"name" => "people"}
        )

      assert json_response(conn, 200)["data"]["name"] == "people"
      assert Collections.get(collection, "k").value == "v"
    end

    test "an editor is refused 403 forbidden and the name stays", %{
      conn: conn
    } do
      {user, project} = member(:editor)
      collection = insert(:collection, project: project, name: "patients")

      conn
      |> as(user)
      |> put_json(
        ~p"/api/projects/#{project.id}/collections/#{collection.id}",
        %{"name" => "people"}
      )
      |> assert_problem(403, :forbidden, [])

      assert Repo.reload!(collection).name == "patients"
    end
  end

  describe "an editor writing items" do
    test "writes one item, then a batch", %{conn: conn} do
      {user, project} = member(:editor)
      collection = insert(:collection, project: project, name: "patients")
      conn = as(conn, user)

      assert json_response(
               put_json(conn, ~p"/collections/patients/one", %{"value" => "1"}),
               200
             ) == %{"upserted" => 1, "error" => nil}

      assert json_response(
               post_json(conn, ~p"/collections/patients", %{
                 "items" => [
                   %{"key" => "two", "value" => "2"},
                   %{"key" => "three", "value" => "3"}
                 ]
               }),
               200
             ) == %{"upserted" => 2, "error" => nil}

      for {key, value} <- [{"one", "1"}, {"two", "2"}, {"three", "3"}],
          do: assert(Collections.get(collection, key).value == value)
    end

    test "a viewer is refused 403 forbidden for single and batch writes", %{
      conn: conn
    } do
      {user, project} = member(:viewer)
      collection = insert(:collection, project: project, name: "patients")
      conn = as(conn, user)

      conn
      |> put_json(~p"/collections/patients/one", %{"value" => "1"})
      |> assert_problem(403, :forbidden, [])

      conn
      |> post_json(~p"/collections/patients", %{
        "items" => [%{"key" => "two", "value" => "2"}]
      })
      |> assert_problem(403, :forbidden, [])

      refute Collections.get(collection, "one")
      refute Collections.get(collection, "two")
    end

    test "a run reads and writes its own project's collections", %{
      conn: conn
    } do
      project = insert(:project)
      collection = insert(:collection, project: project, name: "patients")
      conn = assign_bearer(conn, run_token(project))

      assert json_response(
               put_json(conn, ~p"/collections/patients/one", %{"value" => "1"}),
               200
             ) == %{"upserted" => 1, "error" => nil}

      assert json_response(
               post_json(conn, ~p"/collections/patients", %{
                 "items" => [%{"key" => "two", "value" => "2"}]
               }),
               200
             ) == %{"upserted" => 1, "error" => nil}

      assert %{"key" => "one", "value" => "1"} =
               json_response(get(conn, ~p"/collections/patients/one"), 200)

      assert Collections.get(collection, "two").value == "2"
    end

    test "a run can't reach another project's collection", %{conn: conn} do
      elsewhere = insert(:collection, name: "patients")
      conn = assign_bearer(conn, run_token(insert(:project)))

      for request <- [
            &get(&1, ~p"/collections/patients/one"),
            &put_json(&1, ~p"/collections/patients/one", %{"value" => "1"})
          ] do
        conn |> request.() |> assert_problem(404, :not_found, [])
      end

      refute Collections.get(elsewhere, "one")
    end
  end

  describe "a viewer reading items" do
    test "reads one item and streams them all", %{conn: conn} do
      {user, project} = member(:viewer)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "a", value: "1")
      insert(:collection_item, collection: collection, key: "b", value: "2")
      conn = as(conn, user)

      assert %{"key" => "a", "value" => "1"} =
               json_response(get(conn, ~p"/collections/patients/a"), 200)

      assert %{"items" => items, "cursor" => nil} =
               json_response(get(conn, ~p"/collections/patients"), 200)

      assert Enum.map(items, &{&1["key"], &1["value"]}) == [
               {"a", "1"},
               {"b", "2"}
             ]
    end
  end

  describe "an editor deleting items" do
    test "deletes one item, and a missing one answers deleted 0", %{
      conn: conn
    } do
      {user, project} = member(:editor)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "a", value: "1")
      conn = as(conn, user)

      assert json_response(delete(conn, ~p"/collections/patients/a"), 200) ==
               %{"key" => "a", "deleted" => 1}

      assert json_response(delete(conn, ~p"/collections/patients/a"), 200) ==
               %{"key" => "a", "deleted" => 0}

      refute Collections.get(collection, "a")
    end

    test "deleting all items, or a pattern, is refused to an editor", %{
      conn: conn
    } do
      {user, project} = member(:editor)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "a", value: "1")
      conn = as(conn, user)

      for path <- [~p"/collections/patients", ~p"/collections/patients?key=a*"] do
        conn |> delete(path) |> assert_problem(403, :forbidden, [])
      end

      assert Collections.get(collection, "a")
    end

    test "an admin deletes all items", %{conn: conn} do
      {user, project} = member(:admin)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "a", value: "1")
      insert(:collection_item, collection: collection, key: "b", value: "2")

      conn = conn |> as(user) |> delete(~p"/collections/patients")

      assert json_response(conn, 200) == %{"key" => nil, "deleted" => 2}
      refute Collections.get(collection, "a")
    end

    test "a viewer may not delete an item", %{conn: conn} do
      {user, project} = member(:viewer)
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "a", value: "1")

      conn
      |> as(user)
      |> delete(~p"/collections/patients/a")
      |> assert_problem(403, :forbidden, [])

      assert Collections.get(collection, "a")
    end
  end

  describe "cross-cutting refusals on items" do
    test "a non-collaborator hears 404, as if the collection didn't exist", %{
      conn: conn
    } do
      insert(:collection, name: "patients")
      conn = as(conn, insert(:user))

      for {_verb, request} <- routes_for("patients") do
        conn |> request.() |> assert_problem(404, :not_found, [])
      end
    end

    test "a member who hasn't set up the project's MFA is refused 403", %{
      conn: conn
    } do
      user = insert(:user, mfa_enabled: false)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :owner}]
        )

      insert(:collection, project: project, name: "patients")
      conn = as(conn, user)

      for {_verb, request} <- routes_for("patients") do
        conn |> request.() |> assert_problem(403, :forbidden, [])
      end
    end

    test "a project scheduled for deletion answers 409 to its members", %{
      conn: conn
    } do
      user = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
          project_users: [%{user: user, role: :owner}]
        )

      insert(:collection, project: project, name: "patients")
      conn = as(conn, user)

      for {_verb, request} <- routes_for("patients") do
        conn |> request.() |> assert_problem(409, :scheduled_for_deletion, [])
      end
    end
  end

  describe "cross-cutting refusals on the collection" do
    test "a service account without collections:write is refused 403 insufficient_scope on every route",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])
      project = insert(:project)
      collection = insert(:collection, project: project)
      path = ~p"/api/projects/#{project.id}/collections/#{collection.id}"

      for request <- [
            &get(&1, path),
            &put_json(&1, path, %{"name" => "people"}),
            &delete(&1, path)
          ] do
        body = conn |> request.() |> assert_problem(403, :insufficient_scope, [])
        assert body["scope"] == "collections:write"
      end

      assert Repo.get(Collection, collection.id)
    end

    test "a non-collaborator hears 403 forbidden on every route", %{conn: conn} do
      project = insert(:project)
      collection = insert(:collection, project: project)
      path = ~p"/api/projects/#{project.id}/collections/#{collection.id}"
      conn = as(conn, insert(:user))

      for request <- [
            &get(&1, path),
            &put_json(&1, path, %{"name" => "people"}),
            &delete(&1, path)
          ] do
        conn |> request.() |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
