defmodule LightningWeb.API.Credentials.EnvironmentsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

    credential = existing_credential(owner, project)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: owner,
     project: project,
     credential: credential}
  end

  defp names(credential),
    do: credential |> Credentials.list_environments() |> Enum.map(& &1.name)

  describe "listing" do
    test "lists the names, never the bodies", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn =
        conn
        |> with_pat(owner)
        |> get(~p"/api/credentials/#{credential.id}/environments")

      assert %{"data" => [%{"name" => "main"} = main, %{"name" => "staging"}]} =
               json_response(conn, 200)

      assert Map.keys(main) |> Enum.sort() == [
               "inserted_at",
               "name",
               "updated_at"
             ]
    end
  end

  describe "setting an environment" do
    test "creates one with 201 and replaces it with 200", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      body = Jason.encode!(%{"body" => %{"password" => "prod"}})

      created =
        conn
        |> with_pat(owner)
        |> put(
          ~p"/api/credentials/#{credential.id}/environments/production",
          body
        )

      assert %{"data" => %{"name" => "production"}} = json_response(created, 201)

      replaced =
        conn
        |> with_pat(owner)
        |> put(
          ~p"/api/credentials/#{credential.id}/environments/production",
          body
        )

      assert %{"data" => %{"name" => "production"}} =
               json_response(replaced, 200)

      assert names(credential) == ["main", "production", "staging"]

      assert Credentials.get_credential_body(credential.id, "production").body ==
               %{"password" => "prod"}
    end

    test "the service account may set one", %{conn: conn, credential: credential} do
      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      conn =
        put(
          sa_conn,
          ~p"/api/credentials/#{credential.id}/environments/sandbox",
          Jason.encode!(%{"body" => %{"password" => "x"}})
        )

      assert json_response(conn, 201)["data"]["name"] == "sandbox"
    end

    test "refuses a sixth environment, a bad name and a missing body", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      for name <- ~w(e3 e4 e5) do
        conn
        |> with_pat(owner)
        |> put(
          ~p"/api/credentials/#{credential.id}/environments/#{name}",
          Jason.encode!(%{"body" => %{"a" => "b"}})
        )
        |> json_response(201)
      end

      conn
      |> with_pat(owner)
      |> put(
        ~p"/api/credentials/#{credential.id}/environments/e6",
        Jason.encode!(%{"body" => %{"a" => "b"}})
      )
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "exceeds_limit",
          "detail" => "a credential has at most 5 environments"
        }
      ])

      conn
      |> with_pat(owner)
      |> put(~p"/api/credentials/#{credential.id}/environments/Bad%20Name", "{}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "format",
          "detail" =>
            "must be lowercase letters, digits, - and _, starting with a " <>
              "letter or digit, at most 32 characters"
        },
        %{
          "pointer" => "#/body",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "deleting an environment" do
    test "deletes it", %{conn: conn, owner: owner, credential: credential} do
      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/environments/staging")

      assert response(conn, 204) == ""
      assert names(credential) == ["main"]
    end

    test "the last one can't be deleted, and a missing one is not found", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/nope")
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/staging")
      |> response(204)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/main")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "required",
          "detail" => "a credential must keep one environment"
        }
      ])
    end
  end

  describe "who may reach it" do
    test "a superuser or project member who doesn't own it is refused", %{
      conn: conn,
      project: project,
      credential: credential
    } do
      superuser = insert(:user, role: :superuser)
      admin = insert(:user)
      insert(:project_user, project: project, user: admin, role: :admin)

      for user <- [superuser, admin],
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(user)
        |> get(~p"/api/credentials/#{id}/environments")
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "the service account hears 404 and 400", %{conn: conn} do
      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      sa_conn
      |> get(~p"/api/credentials/#{Ecto.UUID.generate()}/environments")
      |> assert_problem(404, :not_found, [])

      sa_conn
      |> get(~p"/api/credentials/not-a-uuid/environments")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end

    test "a credential scheduled for deletion can't be changed", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      scheduled_for_deletion(credential)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/staging")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
