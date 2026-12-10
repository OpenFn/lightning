defmodule LightningWeb.API.KeychainCredentialsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    admin = insert(:user)

    project =
      insert(:project, project_users: [%{user_id: admin.id, role: :admin}])

    credential = existing_credential(admin, project)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     admin: admin,
     project: project,
     credential: credential}
  end

  defp put_keychain(conn, user, project, id, body),
    do:
      conn
      |> with_pat(user)
      |> put(
        ~p"/api/projects/#{project.id}/keychain_credentials/#{id}",
        Jason.encode!(body)
      )

  describe "creating and replacing" do
    test "an admin creates one with a default, then replaces it", %{
      conn: conn,
      admin: admin,
      project: project,
      credential: credential
    } do
      id = Ecto.UUID.generate()

      body = %{
        "name" => "Per-district DHIS2",
        "path" => "$.district",
        "default_credential_id" => credential.id
      }

      conn1 = put_keychain(conn, admin, project, id, body)

      assert %{"keychain_credential" => keychain} = json_response(conn1, 201)

      assert Map.drop(keychain, ["inserted_at", "updated_at"]) == %{
               "id" => id,
               "project_id" => project.id,
               "name" => "Per-district DHIS2",
               "path" => "$.district",
               "default_credential_id" => credential.id,
               "default_credential_name" => "Acme DHIS2",
               "created_by" => %{"id" => admin.id, "email" => admin.email}
             }

      conn2 =
        put_keychain(conn, admin, project, id, Map.put(body, "path", "$.region"))

      assert json_response(conn2, 200)["keychain_credential"]["path"] ==
               "$.region"
    end

    test "refuses a default credential that isn't linked to the project", %{
      conn: conn,
      admin: admin,
      project: project
    } do
      elsewhere = insert(:credential, user: admin)

      put_keychain(conn, admin, project, Ecto.UUID.generate(), %{
        "name" => "k",
        "path" => "$.a",
        "default_credential_id" => elsewhere.id
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/default_credential_id",
          "code" => "not_found",
          "detail" => "must belong to the same project"
        }
      ])
    end

    test "a support user may create one on a project that allows support", %{
      conn: conn,
      project: project
    } do
      project =
        project
        |> Ecto.Changeset.change(allow_support_access: true)
        |> Lightning.Repo.update!()

      support = insert(:user, support_user: true)

      conn =
        put_keychain(conn, support, project, Ecto.UUID.generate(), %{
          "name" => "k",
          "path" => "$.a"
        })

      assert json_response(conn, 201)["keychain_credential"]["name"] == "k"
    end

    test "an id held in another project is taken", %{
      conn: conn,
      admin: admin,
      project: project
    } do
      other =
        insert(:project, project_users: [%{user_id: admin.id, role: :admin}])

      id = Ecto.UUID.generate()

      put_keychain(conn, admin, other, id, %{"name" => "k", "path" => "$.a"})
      |> json_response(201)

      put_keychain(conn, admin, project, id, %{"name" => "k", "path" => "$.a"})
      |> assert_problem(409, :id_taken, [])
    end
  end

  describe "who may reach it" do
    test "an editor or a stranger is refused, whatever the id", %{
      conn: conn,
      project: project
    } do
      editor = insert(:user)
      insert(:project_user, project: project, user: editor, role: :editor)

      for user <- [editor, insert(:user)],
          id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        put_keychain(conn, user, project, id, %{"name" => "k", "path" => "$.a"})
        |> assert_problem(403, :forbidden, [])

        conn
        |> with_pat(user)
        |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{id}")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "listing and deleting" do
    test "a viewer lists them; an admin deletes one", %{
      conn: conn,
      admin: admin,
      project: project
    } do
      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      id = Ecto.UUID.generate()

      put_keychain(conn, admin, project, id, %{"name" => "k", "path" => "$.a"})
      |> json_response(201)

      listed =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/keychain_credentials")
        |> json_response(200)

      assert Enum.map(listed["keychain_credentials"], & &1["id"]) == [id]

      deleted =
        conn
        |> with_pat(admin)
        |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{id}")

      assert response(deleted, 204) == ""
      assert Credentials.get_keychain_credential(id) == nil
    end
  end

  describe "external ids" do
    test "two credentials in a project or its sandboxes can't share an external id",
         %{conn: conn, admin: admin, project: project} do
      _sandbox = insert(:project, parent: project)

      insert(:credential,
        user: admin,
        external_id: "district-1",
        project_credentials: [%{project_id: project.id}]
      )

      editor = insert(:user)
      insert(:project_user, project: project, user: editor, role: :editor)
      other = insert(:credential, user: editor, external_id: "district-1")

      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{project.id}/credentials/#{other.id}")
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/external_id",
          "code" => "taken",
          "detail" =>
            "another credential with the same external ID already exists in this project"
        }
      ])

      refute Credentials.linked_to_project?(other, project.id)
    end
  end
end
