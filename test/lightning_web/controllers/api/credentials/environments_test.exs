defmodule LightningWeb.API.Credentials.EnvironmentsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp put_env(conn, id, name, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(~p"/api/credentials/#{id}/environments/#{name}", Jason.encode!(body))
  end

  describe "listing" do
    test "the owner lists environment names, never their bodies", %{conn: conn} do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn =
        conn
        |> with_pat(owner)
        |> get(~p"/api/credentials/#{credential.id}/environments")

      assert %{"data" => [main, staging]} = json_response(conn, 200)

      assert Map.keys(main) |> Enum.sort() == [
               "inserted_at",
               "name",
               "updated_at"
             ]

      assert {main["name"], staging["name"]} == {"main", "staging"}
    end
  end

  describe "setting" do
    test "a new environment answers 201, and the service account may set one",
         %{conn: conn} do
      credential = existing_credential(insert(:user), insert(:project))
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn =
        put_env(conn, credential.id, "sandbox", %{
          "body" => %{"password" => "sb"}
        })

      assert %{"data" => %{"name" => "sandbox"}} = json_response(conn, 201)

      assert Credentials.get_credential_body(credential.id, "sandbox").body ==
               %{"password" => "sb"}
    end

    test "replacing an environment answers 200 and leaves the others", %{
      conn: conn
    } do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn =
        conn
        |> with_pat(owner)
        |> put_env(credential.id, "staging", %{"body" => %{"password" => "new"}})

      assert %{"data" => %{"name" => "staging"}} = json_response(conn, 200)

      assert Credentials.get_credential_body(credential.id, "staging").body ==
               %{"password" => "new"}

      assert main_body(credential.id) == %{"password" => "old"}
    end

    test "a bad name, a sixth environment and a missing body are 422", %{
      conn: conn
    } do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      for name <- ["three", "four", "five"] do
        {:ok, _} =
          Credentials.update_credential(
            credential,
            %{
              "credential_bodies" => [%{"name" => name, "body" => %{"a" => "b"}}]
            },
            owner
          )
      end

      owner_conn = with_pat(conn, owner)

      owner_conn
      |> put_env(credential.id, "sixth", %{"body" => %{"a" => "b"}})
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "exceeds_limit",
          "detail" => "a credential has at most 5 environments"
        }
      ])

      owner_conn
      |> put_env(credential.id, "Bad Name", %{})
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "format",
          "detail" =>
            "must be lowercase letters, digits, - and _, starting with a letter or digit, at most 32 characters"
        },
        %{
          "pointer" => "#/body",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "deleting" do
    test "the owner deletes an environment", %{conn: conn} do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/environments/staging")

      assert response(conn, 204) == ""
      assert Credentials.get_credential_body(credential.id, "staging") == nil
    end

    test "the last environment can't be deleted, and an unknown one is 404",
         %{conn: conn} do
      owner = insert(:user)

      credential =
        insert(:credential, user: owner)
        |> with_body(%{name: "main", body: %{"a" => "b"}})

      owner_conn = with_pat(conn, owner)

      owner_conn
      |> delete(~p"/api/credentials/#{credential.id}/environments/main")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "required",
          "detail" => "a credential keeps at least one environment"
        }
      ])

      owner_conn
      |> delete(~p"/api/credentials/#{credential.id}/environments/nope")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "anyone but the owner and the service account gets 403, and a scheduled credential is 409",
         %{conn: conn} do
      owner = insert(:user)
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])
      credential = existing_credential(owner, project)

      scheduled_owner = insert(:user)

      scheduled =
        scheduled_for_deletion(
          existing_credential(scheduled_owner, insert(:project))
        )

      for caller <- [insert(:user), insert(:user, role: :superuser), admin],
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> get(~p"/api/credentials/#{id}/environments")
        |> assert_problem(403, :forbidden, [])
      end

      conn
      |> with_pat(scheduled_owner)
      |> get(~p"/api/credentials/#{scheduled.id}/environments")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
