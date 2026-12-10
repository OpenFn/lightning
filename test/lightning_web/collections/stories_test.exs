defmodule LightningWeb.API.CollectionsStoriesTest do
  @moduledoc """
  One journey per thing a person does with collections, through the router:
  an admin creates, renames and deletes a collection, an editor writes and
  deletes items, a viewer reads them, and a run reads and writes its own
  project's collections.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCollectionsHelpers
  import Lightning.Factories

  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Repo

  setup %{conn: conn} do
    [owner, admin, editor, viewer] = insert_list(4, :user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    as = fn user ->
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))
    end

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      project: project,
      admin: as.(admin),
      editor: as.(editor),
      viewer: as.(viewer)
    }
  end

  defp put_collection(conn, project_id, id, name) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      ~p"/api/projects/#{project_id}/collections/#{id}",
      Jason.encode!(%{"name" => name})
    )
  end

  describe "an admin creating a collection" do
    test "names are unique within the project, but another project may reuse one",
         %{admin: admin, editor: editor, project: project} do
      id = Ecto.UUID.generate()

      assert json_response(
               put_collection(admin, project.id, id, "patients"),
               201
             ) ==
               %{
                 "data" => %{
                   "id" => id,
                   "project_id" => project.id,
                   "name" => "patients"
                 }
               }

      admin
      |> put_collection(project.id, Ecto.UUID.generate(), "patients")
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "taken",
          "detail" => "A collection with this name already exists"
        }
      ])

      insert(:collection, name: "visits")

      assert json_response(
               put_collection(admin, project.id, Ecto.UUID.generate(), "visits"),
               201
             )

      editor
      |> put_collection(project.id, Ecto.UUID.generate(), "by-editor")
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "an editor writing items" do
    test "writes one item, then a batch, which a viewer then reads",
         %{editor: editor, viewer: viewer, project: project} do
      collection = insert(:collection, project: project, name: "patients")

      assert json_response(
               put(editor, ~p"/collections/patients/p-1", %{value: "one"}),
               200
             ) == %{"upserted" => 1, "error" => nil}

      assert json_response(
               post(editor, ~p"/collections/patients", %{
                 items: [
                   %{key: "p-2", value: "two"},
                   %{key: "p-3", value: "three"}
                 ]
               }),
               200
             ) == %{"upserted" => 2, "error" => nil}

      assert json_response(get(viewer, ~p"/collections/patients/p-2"), 200)[
               "value"
             ] == "two"

      %{"items" => items, "cursor" => nil} =
        json_response(get(viewer, ~p"/collections/patients"), 200)

      assert Enum.map(items, & &1["key"]) == ["p-1", "p-2", "p-3"]
      assert Collections.get(collection, "p-3").value == "three"
    end

    test "a viewer may not write, one item or a batch",
         %{viewer: viewer, project: project} do
      collection = insert(:collection, project: project, name: "patients")

      viewer
      |> put(~p"/collections/patients/p-1", %{value: "one"})
      |> assert_problem(403, :forbidden, [])

      viewer
      |> post(~p"/collections/patients", %{items: [%{key: "p-2", value: "x"}]})
      |> assert_problem(403, :forbidden, [])

      assert Collections.get(collection, "p-1") == nil
      assert Collections.get(collection, "p-2") == nil
    end

    test "a run reads and writes its own project's collection, and not another project's",
         %{conn: conn, project: project} do
      insert(:collection, project: project, name: "patients")
      other = insert(:collection, name: "elsewhere")

      run = assign_bearer(conn, run_token(project))

      assert json_response(
               put(run, ~p"/collections/patients/p-1", %{value: "from-run"}),
               200
             ) == %{"upserted" => 1, "error" => nil}

      assert json_response(get(run, ~p"/collections/patients/p-1"), 200)[
               "value"
             ] == "from-run"

      run
      |> put(~p"/collections/elsewhere/p-1", %{value: "x"})
      |> assert_problem(404, :not_found, [])

      assert Collections.get(other, "p-1") == nil
    end
  end

  describe "an editor deleting items" do
    test "deletes one item, and deleting a missing item is not an error",
         %{editor: editor, project: project} do
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "p-1")

      assert json_response(delete(editor, ~p"/collections/patients/p-1"), 200) ==
               %{"key" => "p-1", "deleted" => 1}

      assert json_response(delete(editor, ~p"/collections/patients/p-1"), 200) ==
               %{"key" => "p-1", "deleted" => 0}
    end

    test "deleting all items needs an admin",
         %{editor: editor, admin: admin, project: project} do
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "p-1")
      insert(:collection_item, collection: collection, key: "p-2")

      editor
      |> delete(~p"/collections/patients")
      |> assert_problem(403, :forbidden, [])

      assert json_response(delete(admin, ~p"/collections/patients"), 200) ==
               %{"key" => nil, "deleted" => 2}
    end
  end

  describe "an admin renaming and deleting a collection" do
    test "renames, keeping the items, which an editor may not do",
         %{admin: admin, editor: editor, project: project} do
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "p-1", value: "v")

      editor
      |> put_collection(project.id, collection.id, "people")
      |> assert_problem(403, :forbidden, [])

      assert json_response(
               put_collection(admin, project.id, collection.id, "people"),
               200
             )["data"]["name"] == "people"

      assert json_response(get(admin, ~p"/collections/people/p-1"), 200)[
               "value"
             ] == "v"
    end

    test "deletes the collection and its items, which an editor may not do",
         %{admin: admin, editor: editor, project: project} do
      collection = insert(:collection, project: project, name: "patients")
      insert(:collection_item, collection: collection, key: "p-1")

      editor
      |> delete(~p"/api/projects/#{project.id}/collections/#{collection.id}")
      |> assert_problem(403, :forbidden, [])

      assert admin
             |> delete(
               ~p"/api/projects/#{project.id}/collections/#{collection.id}"
             )
             |> response(204) == ""

      refute Repo.get(Collection, collection.id)

      admin
      |> get(~p"/collections/patients/p-1")
      |> assert_problem(404, :not_found, [])
    end
  end
end
