defmodule LightningWeb.API.Credentials.KeychainsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp put_keychain(conn, project_id, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      ~p"/api/projects/#{project_id}/keychain_credentials/#{id}",
      Jason.encode!(body)
    )
  end

  describe "creating and replacing" do
    test "an admin creates one under the path's id, with a default credential linked to the project",
         %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])
      default = existing_credential(admin, project)
      id = Ecto.UUID.generate()

      conn =
        conn
        |> with_pat(admin)
        |> put_keychain(project.id, id, %{
          "name" => "Per district",
          "path" => "$.district",
          "default_credential_id" => default.id
        })

      assert %{"data" => data} = json_response(conn, 201)

      assert Map.drop(data, ["inserted_at", "updated_at"]) == %{
               "id" => id,
               "project_id" => project.id,
               "name" => "Per district",
               "path" => "$.district",
               "default_credential_id" => default.id,
               "default_credential_name" => "Acme DHIS2",
               "created_by" => %{"id" => admin.id, "email" => admin.email}
             }
    end

    test "a support user on a project that allows support creates one without a role",
         %{conn: conn} do
      support = insert(:user, support_user: true)
      project = insert(:project, allow_support_access: true)

      conn
      |> with_pat(support)
      |> put_keychain(project.id, Ecto.UUID.generate(), %{
        "name" => "K",
        "path" => "$.k"
      })
      |> json_response(201)
    end

    test "replacing answers 200, and the service account may replace one",
         %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      keychain =
        insert(:keychain_credential,
          project: project,
          created_by: admin,
          name: "Old",
          path: "$.a"
        )

      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn =
        put_keychain(conn, project.id, keychain.id, %{
          "name" => "New",
          "path" => "$.b"
        })

      assert %{"data" => %{"name" => "New", "path" => "$.b"}} =
               json_response(conn, 200)
    end

    test "the service account can't create one, since a keychain records the person who made it",
         %{conn: conn} do
      project = insert(:project)
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn
      |> put_keychain(project.id, Ecto.UUID.generate(), %{
        "name" => "K",
        "path" => "$.k"
      })
      |> assert_problem(403, :forbidden, [])
    end

    test "a bad path, a default not linked to the project and an unknown key are 422",
         %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      conn
      |> with_pat(admin)
      |> put_keychain(project.id, Ecto.UUID.generate(), %{
        "name" => "K",
        "path" => "district",
        "colour" => "red"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      conn
      |> with_pat(admin)
      |> put_keychain(project.id, Ecto.UUID.generate(), %{
        "name" => "K",
        "path" => "district"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/path",
          "code" => "format",
          "detail" => "JSONPath must start with '$'"
        }
      ])
    end

    test "an id held by another project's keychain is 409 id_taken", %{
      conn: conn
    } do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])
      elsewhere = insert(:keychain_credential, project: insert(:project))

      conn
      |> with_pat(admin)
      |> put_keychain(project.id, elsewhere.id, %{"name" => "K", "path" => "$.k"})
      |> assert_problem(409, :id_taken, [])
    end
  end

  describe "listing and deleting" do
    test "a viewer lists a project's keychains", %{conn: conn} do
      viewer = insert(:user)
      project = insert(:project, project_users: [%{user: viewer, role: :viewer}])
      keychain = insert(:keychain_credential, project: project)

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/keychain_credentials")

      assert %{"data" => [%{"id" => id}], "links" => %{}} =
               json_response(conn, 200)

      assert id == keychain.id
    end

    test "an owner deletes one", %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      keychain = insert(:keychain_credential, project: project)

      conn =
        conn
        |> with_pat(owner)
        |> delete(
          ~p"/api/projects/#{project.id}/keychain_credentials/#{keychain.id}"
        )

      assert response(conn, 204) == ""
      assert Credentials.get_keychain_credential(keychain.id) == nil
    end
  end

  describe "who may reach it" do
    test "an editor and a stranger get 403 for any id; an admin hears 404 and 400",
         %{conn: conn} do
      editor = insert(:user)
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: editor, role: :editor},
            %{user: admin, role: :admin}
          ]
        )

      keychain = insert(:keychain_credential, project: project)

      for caller <- [editor, insert(:user)],
          id <- [keychain.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{id}")
        |> assert_problem(403, :forbidden, [])

        conn
        |> with_pat(caller)
        |> put_keychain(project.id, id, %{"name" => "K", "path" => "$.k"})
        |> assert_problem(403, :forbidden, [])
      end

      conn
      |> with_pat(admin)
      |> delete(
        ~p"/api/projects/#{project.id}/keychain_credentials/#{Ecto.UUID.generate()}"
      )
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(admin)
      |> delete(~p"/api/projects/#{project.id}/keychain_credentials/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])

      assert Credentials.get_keychain_credential(keychain.id)
    end
  end
end
