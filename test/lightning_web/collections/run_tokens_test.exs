defmodule LightningWeb.API.CollectionsRunTokensTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCollectionsHelpers

  alias Lightning.Collections.Item
  alias Lightning.Repo

  setup %{conn: conn} do
    project = insert(:project)
    collection = insert(:collection, project: project)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(run_token(project))

    %{conn: conn, project: project, collection: collection}
  end

  defp keys(collection) do
    Repo.all(
      from i in Item,
        where: i.collection_id == ^collection.id,
        select: i.key,
        order_by: i.key
    )
  end

  describe "a run in the collection's project" do
    test "writes one item, writes a batch, reads them and deletes one", %{
      conn: conn,
      collection: collection
    } do
      name = collection.name

      assert conn
             |> put(~p"/collections/#{name}/one", %{value: "1"})
             |> json_response(200) == %{"upserted" => 1, "error" => nil}

      assert conn
             |> post(~p"/collections/#{name}", %{
               items: [%{key: "two", value: "2"}, %{key: "three", value: "3"}]
             })
             |> json_response(200) == %{"upserted" => 2, "error" => nil}

      assert %{"key" => "two", "value" => "2"} =
               conn |> get(~p"/collections/#{name}/two") |> json_response(200)

      assert %{"items" => items, "cursor" => nil} =
               conn |> get(~p"/collections/#{name}") |> json_response(200)

      assert items |> Enum.map(& &1["key"]) |> Enum.sort() ==
               ["one", "three", "two"]

      assert conn
             |> delete(~p"/collections/#{name}/one")
             |> json_response(200) == %{"key" => "one", "deleted" => 1}

      assert keys(collection) == ["three", "two"]
    end
  end

  describe "deleting every item" do
    test "a run deletes every item, or those matching a pattern", %{
      conn: conn,
      collection: collection
    } do
      for key <- ["a-1", "a-2", "b-1"] do
        insert(:collection_item, collection: collection, key: key)
      end

      assert conn
             |> delete(~p"/collections/#{collection.name}?key=a-*")
             |> json_response(200) == %{"key" => "a-*", "deleted" => 2}

      assert keys(collection) == ["b-1"]

      assert conn
             |> delete(~p"/collections/#{collection.name}")
             |> json_response(200) == %{"key" => nil, "deleted" => 1}

      assert keys(collection) == []
    end
  end

  describe "a run in another project" do
    test "answers 404 on every route for a collection only another project has, and changes nothing",
         %{collection: collection} do
      insert(:collection_item, collection: collection, key: "k", value: "kept")

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> assign_bearer(run_token(insert(:project)))

      for {_verb, request} <- routes_for(collection.name) do
        assert_problem(request.(conn), 404, :not_found, [])
      end

      assert keys(collection) == ["k"]
      assert Repo.get_by!(Item, collection_id: collection.id).value == "kept"
    end
  end
end
