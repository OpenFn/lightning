defmodule LightningWeb.API.V3.Collections.RenamingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  alias Lightning.Collections.Collection
  alias Lightning.Repo

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp put_v3(conn, project_id, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      ~p"/api/v3/projects/#{project_id}/collections/#{id}",
      Jason.encode!(body)
    )
  end

  defp document(name),
    do: %{
      "data" => %{"type" => "collections", "attributes" => %{"name" => name}}
    }

  setup do
    admin = insert(:user)
    editor = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    collection = insert(:collection, project: project, name: "patients")
    insert(:collection_item, collection: collection, key: "a", value: "1")

    %{admin: admin, editor: editor, project: project, collection: collection}
  end

  test "an admin renames a collection, keeping its items", %{
    conn: conn,
    admin: admin,
    project: project,
    collection: collection
  } do
    conn =
      conn
      |> as(admin)
      |> put_v3(project.id, collection.id, document("people"))

    assert json_response(conn, 200) == %{
             "data" => %{
               "type" => "collections",
               "id" => collection.id,
               "attributes" => %{"name" => "people"},
               "relationships" => %{
                 "project" => %{
                   "data" => %{"type" => "projects", "id" => project.id}
                 }
               }
             },
             "links" => %{
               "self" =>
                 "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/collections/#{collection.id}"
             }
           }

    assert %Collection{name: "people"} = Repo.get(Collection, collection.id)

    assert Repo.aggregate(
             Ecto.assoc(Repo.get(Collection, collection.id), :items),
             :count
           ) == 1
  end

  test "a name another collection in the project holds is 422 at the attribute",
       %{conn: conn, admin: admin, project: project, collection: collection} do
    insert(:collection, project: project, name: "taken")

    conn =
      conn
      |> as(admin)
      |> put_v3(project.id, collection.id, document("taken"))

    assert_problem(conn, 422, :invalid, [
      %{
        "pointer" => "#/data/attributes/name",
        "code" => "taken",
        "detail" => "A collection with this name already exists"
      }
    ])

    assert Repo.get(Collection, collection.id).name == "patients"
  end

  test "an editor, and a non-member, get 403 for an existing, unknown or malformed id",
       %{conn: conn, editor: editor, project: project, collection: collection} do
    stranger = insert(:user)

    for user <- [editor, stranger],
        id <- [collection.id, Ecto.UUID.generate(), "nope"] do
      conn
      |> as(user)
      |> put_v3(project.id, id, document("people"))
      |> assert_problem(403, :forbidden, [])
    end

    assert Repo.get(Collection, collection.id).name == "patients"
  end

  test "reading on v3 answers the collection document", %{
    conn: conn,
    admin: admin,
    project: project,
    collection: collection
  } do
    conn =
      conn
      |> as(admin)
      |> get(~p"/api/v3/projects/#{project.id}/collections/#{collection.id}")

    assert %{
             "data" => %{
               "type" => "collections",
               "attributes" => %{"name" => "patients"}
             }
           } =
             json_response(conn, 200)
  end
end
