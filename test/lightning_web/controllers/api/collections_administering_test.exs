defmodule LightningWeb.API.CollectionsAdministeringTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collections.Collection
  alias Lightning.Repo

  setup %{conn: conn} do
    %{
      conn: put_req_header(conn, "accept", "application/json"),
      superuser: insert(:user, role: :superuser)
    }
  end

  describe "listing every collection" do
    test "a superuser sees every project's collections with the project's name",
         %{conn: conn, superuser: superuser} do
      project = insert(:project, name: "malaria")
      other = insert(:project, name: "cholera")
      a = insert(:collection, project: project, name: "a-patients")
      b = insert(:collection, project: other, name: "b-sites")

      body =
        conn
        |> with_pat(superuser)
        |> get(~p"/api/collections")
        |> json_response(200)

      assert [
               %{
                 "id" => a_id,
                 "name" => "a-patients",
                 "project_id" => a_project,
                 "project_name" => "malaria",
                 "byte_size_sum" => 0
               },
               %{"id" => b_id, "project_name" => "cholera"}
             ] = body["data"]

      assert {a_id, a_project, b_id} == {a.id, project.id, b.id}
      assert body["links"]["next"] == nil
    end

    test "a person who isn't a superuser is refused", %{conn: conn} do
      user = insert(:user)
      insert(:project, project_users: [%{user: user, role: :owner}])

      conn
      |> with_pat(user)
      |> get(~p"/api/collections")
      |> assert_problem(403, :forbidden, [])
    end

    test "the service account needs collections:write", %{conn: conn} do
      {account, _key} = service_account_with_key()
      Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)

      conn
      |> with_scopes(account, ["projects:write"])
      |> get(~p"/api/collections")
      |> assert_problem(403, :insufficient_scope, [])

      assert conn
             |> with_scopes(account, ["collections:write"])
             |> get(~p"/api/collections")
             |> json_response(200)
    end
  end

  describe "deleting a collection" do
    test "a superuser deletes any project's collection and its items", %{
      conn: conn,
      superuser: superuser
    } do
      collection = insert(:collection)

      assert conn
             |> with_pat(superuser)
             |> delete(
               ~p"/api/projects/#{collection.project_id}/collections/#{collection.id}"
             )
             |> response(204)

      refute Repo.get(Collection, collection.id)
    end

    test "an editor is refused, and a collection of another project is 404", %{
      conn: conn,
      superuser: superuser
    } do
      editor = insert(:user)
      project = insert(:project, project_users: [%{user: editor, role: :editor}])
      collection = insert(:collection, project: project)
      elsewhere = insert(:collection)

      conn
      |> with_pat(editor)
      |> delete(~p"/api/projects/#{project.id}/collections/#{collection.id}")
      |> assert_problem(403, :forbidden, [])

      conn
      |> with_pat(superuser)
      |> delete(~p"/api/projects/#{project.id}/collections/#{elsewhere.id}")
      |> assert_problem(404, :not_found, [])

      assert Repo.get(Collection, collection.id)
      assert Repo.get(Collection, elsewhere.id)
    end

    test "a collection another request deletes mid-write answers 409 concurrent_edit",
         %{conn: conn, superuser: superuser} do
      collection = insert(:collection)

      after_first_query("collections", collection.id, fn id ->
        Repo.query!("DELETE FROM collections WHERE id = $1", [id])
      end)

      conn
      |> with_pat(superuser)
      |> delete(
        ~p"/api/projects/#{collection.project_id}/collections/#{collection.id}"
      )
      |> assert_problem(409, :concurrent_edit, [])
    end
  end
end
