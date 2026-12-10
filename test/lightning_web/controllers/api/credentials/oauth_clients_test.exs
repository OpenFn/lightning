defmodule LightningWeb.API.Credentials.OauthClientsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.OauthClients

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  @client %{
    "name" => "Google Sheets",
    "client_id" => "1234.apps.googleusercontent.com",
    "client_secret" => "shh",
    "authorization_endpoint" => "https://accounts.google.com/o/oauth2/v2/auth",
    "token_endpoint" => "https://oauth2.googleapis.com/token",
    "mandatory_scopes" => "openid,email"
  }

  defp put_client(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(~p"/api/oauth_clients/#{id}", Jason.encode!(body))
  end

  describe "creating and replacing" do
    test "a person creates a client under the path's id, linked to a project they edit, without the secret in the reply",
         %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :editor}])
      id = Ecto.UUID.generate()

      conn =
        conn
        |> with_pat(user)
        |> put_client(id, Map.put(@client, "project_ids", [project.id]))

      assert %{"data" => data} = json_response(conn, 201)

      assert Map.drop(data, ["inserted_at", "updated_at"]) == %{
               "id" => id,
               "name" => "Google Sheets",
               "client_id" => "1234.apps.googleusercontent.com",
               "authorization_endpoint" =>
                 "https://accounts.google.com/o/oauth2/v2/auth",
               "token_endpoint" => "https://oauth2.googleapis.com/token",
               "revocation_endpoint" => nil,
               "userinfo_endpoint" => nil,
               "introspection_endpoint" => nil,
               "scopes_doc_url" => nil,
               "mandatory_scopes" => "openid,email",
               "optional_scopes" => nil,
               "global" => false,
               "user_id" => user.id,
               "project_ids" => [project.id]
             }

      assert OauthClients.get_client(id).client_secret == "shh"
    end

    test "a replace that leaves out the secret keeps it, and project_ids is the whole list",
         %{conn: conn} do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :editor}])

      client =
        insert(:oauth_client,
          user: user,
          client_secret: "kept",
          project_oauth_clients: [%{project_id: project.id}]
        )

      conn =
        conn
        |> with_pat(user)
        |> put_client(
          client.id,
          @client |> Map.delete("client_secret") |> Map.put("project_ids", [])
        )

      assert %{"data" => %{"project_ids" => [], "name" => "Google Sheets"}} =
               json_response(conn, 200)

      assert OauthClients.get_client(client.id).client_secret == "kept"
    end

    test "a superuser may make a client global; anyone else is refused with not_allowed",
         %{conn: conn} do
      conn
      |> with_pat(insert(:user, role: :superuser))
      |> put_client(Ecto.UUID.generate(), Map.put(@client, "global", true))
      |> json_response(201)
      |> then(fn %{"data" => data} -> assert data["global"] end)

      conn
      |> with_pat(insert(:user))
      |> put_client(Ecto.UUID.generate(), Map.put(@client, "global", true))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/global",
          "code" => "not_allowed",
          "detail" => "only a superuser may make a client global"
        }
      ])
    end

    test "linking a project where the caller is only a viewer, or can't see, is a 422 per link",
         %{conn: conn} do
      user = insert(:user)
      viewed = insert(:project, project_users: [%{user: user, role: :viewer}])

      conn
      |> with_pat(user)
      |> put_client(
        Ecto.UUID.generate(),
        Map.put(@client, "project_ids", [viewed.id, insert(:project).id])
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/project_ids/0",
          "code" => "no_access",
          "detail" => "you may not link a client to this project"
        },
        %{
          "pointer" => "#/project_ids/1",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end

    test "a missing required field is 422", %{conn: conn} do
      conn
      |> with_pat(insert(:user))
      |> put_client(Ecto.UUID.generate(), Map.delete(@client, "token_endpoint"))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/token_endpoint",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "listing" do
    test "a person lists their own clients and the global ones", %{conn: conn} do
      user = insert(:user)
      mine = insert(:oauth_client, user: user, name: "A mine")
      global = insert(:oauth_client, global: true, name: "B global")
      _other = insert(:oauth_client, name: "C other")

      conn = conn |> with_pat(user) |> get(~p"/api/oauth_clients")

      assert %{"data" => data} = json_response(conn, 200)
      assert Enum.map(data, & &1["id"]) == [mine.id, global.id]
    end

    test "a project member lists the clients linked to it and the global ones",
         %{conn: conn} do
      viewer = insert(:user)
      project = insert(:project, project_users: [%{user: viewer, role: :viewer}])

      linked =
        insert(:oauth_client,
          name: "A linked",
          project_oauth_clients: [%{project_id: project.id}]
        )

      global = insert(:oauth_client, global: true, name: "B global")
      _other = insert(:oauth_client, name: "C other")

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/oauth_clients")

      assert %{"data" => data} = json_response(conn, 200)
      assert Enum.map(data, & &1["id"]) == [linked.id, global.id]
    end
  end

  describe "deleting" do
    test "the owner deletes their client", %{conn: conn} do
      user = insert(:user)
      client = insert(:oauth_client, user: user)

      conn =
        conn |> with_pat(user) |> delete(~p"/api/oauth_clients/#{client.id}")

      assert response(conn, 204) == ""
      assert OauthClients.get_client(client.id) == nil
    end
  end

  describe "who may reach it" do
    test "someone else's client, an unknown id to delete, and the service account all get 403",
         %{conn: conn} do
      client = insert(:oauth_client, user: insert(:user))
      stranger = with_pat(conn, insert(:user))
      {service_account, _} = with_service_account(conn, ["credentials:write"])

      stranger
      |> put_client(client.id, @client)
      |> assert_problem(403, :forbidden, [])

      for id <- [client.id, Ecto.UUID.generate()] do
        stranger
        |> delete(~p"/api/oauth_clients/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      service_account
      |> put_client(Ecto.UUID.generate(), @client)
      |> assert_problem(403, :forbidden, [])

      service_account
      |> get(~p"/api/oauth_clients")
      |> assert_problem(403, :forbidden, [])

      stranger
      |> get(~p"/api/projects/#{insert(:project).id}/oauth_clients")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
