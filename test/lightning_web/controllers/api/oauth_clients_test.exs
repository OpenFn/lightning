defmodule LightningWeb.API.OauthClientsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.OauthClients

  setup %{conn: conn} do
    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: insert(:user)}
  end

  defp client_body(attrs \\ %{}) do
    Map.merge(
      %{
        "name" => "Google Sheets",
        "client_id" => "1234.apps.googleusercontent.com",
        "client_secret" => "shh",
        "authorization_endpoint" =>
          "https://accounts.google.com/o/oauth2/v2/auth",
        "token_endpoint" => "https://oauth2.googleapis.com/token",
        "mandatory_scopes" => "openid,email"
      },
      attrs
    )
  end

  defp put_client(conn, user, id, body),
    do:
      conn
      |> with_pat(user)
      |> put(~p"/api/oauth_clients/#{id}", Jason.encode!(body))

  describe "registering a client" do
    test "creates it under the path's id, shared with a project, without its secret",
         %{conn: conn, owner: owner} do
      project =
        insert(:project, project_users: [%{user_id: owner.id, role: :editor}])

      id = Ecto.UUID.generate()

      conn =
        put_client(
          conn,
          owner,
          id,
          client_body(%{"project_ids" => [project.id]})
        )

      response = json_response(conn, 201)["oauth_client"]

      assert %{
               "id" => ^id,
               "name" => "Google Sheets",
               "global" => false,
               "project_ids" => [project_id],
               "mandatory_scopes" => "openid,email"
             } = response

      assert project_id == project.id
      assert response["user_id"] == owner.id
      refute Map.has_key?(response, "client_secret")
      assert OauthClients.get_client(id).client_secret == "shh"
    end

    test "replacing without client_secret keeps it", %{conn: conn, owner: owner} do
      id = Ecto.UUID.generate()
      put_client(conn, owner, id, client_body()) |> json_response(201)

      conn =
        put_client(
          conn,
          owner,
          id,
          client_body(%{"name" => "Sheets"}) |> Map.delete("client_secret")
        )

      assert json_response(conn, 200)["oauth_client"]["name"] == "Sheets"
      assert OauthClients.get_client(id).client_secret == "shh"
    end

    test "a superuser may make it global; anyone else is refused", %{
      conn: conn,
      owner: owner
    } do
      superuser = insert(:user, role: :superuser)

      conn
      |> put_client(
        owner,
        Ecto.UUID.generate(),
        client_body(%{"global" => true})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/global",
          "code" => "not_allowed",
          "detail" => "only a superuser may make a client global"
        }
      ])

      id = Ecto.UUID.generate()
      conn = put_client(conn, superuser, id, client_body(%{"global" => true}))
      assert json_response(conn, 201)["oauth_client"]["global"] == true
    end

    test "linking needs editor or above in the project", %{
      conn: conn,
      owner: owner
    } do
      viewing =
        insert(:project, project_users: [%{user_id: owner.id, role: :viewer}])

      hidden = insert(:project)

      conn
      |> put_client(
        owner,
        Ecto.UUID.generate(),
        client_body(%{"project_ids" => [viewing.id, hidden.id]})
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

    test "refuses missing required fields", %{conn: conn, owner: owner} do
      conn
      |> put_client(owner, Ecto.UUID.generate(), %{"name" => "x"})
      |> assert_problem(422, :invalid, :any)
    end
  end

  describe "who may reach it" do
    test "anyone but the owner, and the service account, is refused", %{
      conn: conn,
      owner: owner
    } do
      client = insert(:oauth_client, user: owner)
      other = insert(:user)
      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      for id <- [client.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(other)
        |> delete(~p"/api/oauth_clients/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      conn
      |> put_client(other, client.id, client_body())
      |> assert_problem(403, :forbidden, [])

      sa_conn
      |> put(
        ~p"/api/oauth_clients/#{Ecto.UUID.generate()}",
        Jason.encode!(client_body())
      )
      |> assert_problem(403, :forbidden, [])

      assert OauthClients.get_client(client.id)
    end
  end

  describe "listing" do
    test "lists your own clients and the global ones", %{
      conn: conn,
      owner: owner
    } do
      mine = insert(:oauth_client, user: owner, name: "a mine")
      global = insert(:oauth_client, global: true, name: "b global")
      _theirs = insert(:oauth_client, name: "c theirs")

      conn = conn |> with_pat(owner) |> get(~p"/api/oauth_clients")

      assert %{"oauth_clients" => clients, "links" => %{"next" => nil}} =
               json_response(conn, 200)

      assert Enum.map(clients, & &1["id"]) == [mine.id, global.id]
    end

    test "a project's list is open to its members only", %{
      conn: conn,
      owner: owner
    } do
      project =
        insert(:project, project_users: [%{user_id: owner.id, role: :viewer}])

      linked =
        insert(:oauth_client,
          name: "linked",
          project_oauth_clients: [%{project_id: project.id}]
        )

      conn
      |> with_pat(owner)
      |> get(~p"/api/projects/#{project.id}/oauth_clients")
      |> json_response(200)
      |> Map.fetch!("oauth_clients")
      |> Enum.map(& &1["id"])
      |> then(&assert(&1 == [linked.id]))

      conn
      |> with_pat(insert(:user))
      |> get(~p"/api/projects/#{project.id}/oauth_clients")
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "deleting" do
    test "the owner deletes it", %{conn: conn, owner: owner} do
      client = insert(:oauth_client, user: owner)

      conn =
        conn |> with_pat(owner) |> delete(~p"/api/oauth_clients/#{client.id}")

      assert response(conn, 204) == ""
      refute OauthClients.get_client(client.id)
    end
  end
end
