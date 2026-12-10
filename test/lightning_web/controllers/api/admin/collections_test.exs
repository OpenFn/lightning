defmodule LightningWeb.API.Admin.CollectionsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Auditing.Audit
  alias Lightning.Collections.Collection
  alias Lightning.Repo

  setup %{conn: conn} do
    superuser = insert(:user, role: :superuser)

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> with_pat(superuser),
      superuser: superuser
    }
  end

  describe "ADMIN-09 listing every collection" do
    test "a superuser lists every project's collections with project names and sizes",
         %{conn: conn} do
      p1 = insert(:project, name: "alpha")
      p2 = insert(:project, name: "beta")
      c1 = insert(:collection, project: p1, name: "b-col", byte_size_sum: 10)
      c2 = insert(:collection, project: p2, name: "a-col", byte_size_sum: 20)

      body = conn |> get(~p"/api/collections") |> json_response(200)

      assert [
               %{
                 "id" => c2.id,
                 "project_id" => p2.id,
                 "name" => "a-col",
                 "byte_size_sum" => 20,
                 "project_name" => "beta"
               },
               %{
                 "id" => c1.id,
                 "project_id" => p1.id,
                 "name" => "b-col",
                 "byte_size_sum" => 10,
                 "project_name" => "alpha"
               }
             ] == body["data"]

      sorted =
        conn
        |> get(~p"/api/collections?sort=-byte_size_sum")
        |> json_response(200)

      assert Enum.map(sorted["data"], & &1["id"]) == [c2.id, c1.id]
      assert sorted["links"]["self"] =~ "sort=-byte_size_sum"
    end

    test "an unknown sort answers 400", %{conn: conn} do
      conn = get(conn, ~p"/api/collections?sort=size")

      assert_problem(conn, 400, :invalid_parameter, [
        %{"parameter" => "sort", "code" => "invalid", "detail" => "is invalid"}
      ])
    end

    test "a person who isn't a superuser is refused, even a project owner" do
      owner = insert(:user)
      insert(:project, project_users: [%{user: owner, role: :owner}])

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_pat(owner)
        |> get(~p"/api/collections")

      assert_problem(conn, 403, :forbidden, [])
    end

    test "the service account lists with collections:write, not without" do
      {conn, account} =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_service_account(["collections:write"])

      assert %{"data" => _} =
               conn |> get(~p"/api/collections") |> json_response(200)

      refused =
        conn
        |> with_scopes(account, ["projects:write"])
        |> get(~p"/api/collections")

      assert_problem(refused, 403, :insufficient_scope)
    end
  end

  describe "ADMIN-09 managing a collection in any project" do
    test "a superuser who isn't a member lists, reads, renames and deletes a project's collections",
         %{conn: conn, superuser: superuser} do
      project = insert(:project)
      collection = insert(:collection, project: project, name: "patients")

      assert %{"data" => [%{"id" => id}]} =
               conn
               |> get(~p"/api/projects/#{project.id}/collections")
               |> json_response(200)

      assert id == collection.id

      assert %{"data" => %{"name" => "patients"}} =
               conn
               |> get(
                 ~p"/api/projects/#{project.id}/collections/#{collection.id}"
               )
               |> json_response(200)

      assert %{"data" => %{"name" => "people"}} =
               conn
               |> put(
                 ~p"/api/projects/#{project.id}/collections/#{collection.id}",
                 %{
                   name: "people"
                 }
               )
               |> json_response(200)

      deleted =
        delete(
          conn,
          ~p"/api/projects/#{project.id}/collections/#{collection.id}"
        )

      assert response(deleted, 204) == ""
      refute Repo.get(Collection, collection.id)

      assert Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^collection.id and a.event == "deleted" and
                     a.actor_id == ^superuser.id
             )

      gone =
        delete(
          conn,
          ~p"/api/projects/#{project.id}/collections/#{collection.id}"
        )

      assert_problem(gone, 404, :not_found, [])
    end

    test "a collection in another project is missing", %{conn: conn} do
      project = insert(:project)
      other = insert(:collection, project: insert(:project))

      conn =
        delete(conn, ~p"/api/projects/#{project.id}/collections/#{other.id}")

      assert_problem(conn, 404, :not_found, [])
      assert Repo.get(Collection, other.id)
    end

    test "an editor can't delete a collection; an admin can" do
      editor = insert(:user)
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: editor, role: :editor},
            %{user: admin, role: :admin}
          ]
        )

      collection = insert(:collection, project: project)
      base = put_req_header(build_conn(), "accept", "application/json")
      path = ~p"/api/projects/#{project.id}/collections/#{collection.id}"

      assert_problem(
        base |> with_pat(editor) |> delete(path),
        403,
        :forbidden,
        []
      )

      assert base |> with_pat(admin) |> delete(path) |> response(204)
    end
  end
end
