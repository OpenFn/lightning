defmodule LightningWeb.API.Credentials.EnvironmentsTest do
  @moduledoc """
  A credential's environments: separate values per environment, kept by the
  owner (or the service account), never returned.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: owner,
     project: project,
     credential: existing_credential(owner, project)}
  end

  defp names(response), do: Enum.map(response["data"], & &1["name"])

  describe "listing" do
    test "lists names and timestamps, never bodies", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      response =
        conn
        |> with_pat(owner)
        |> get(~p"/api/credentials/#{credential.id}/environments")
        |> json_response(200)

      assert names(response) == ["main", "staging"]

      assert Enum.all?(
               response["data"],
               &(Map.keys(&1) |> Enum.sort() == ~w(inserted_at name updated_at))
             )
    end

    test "is refused to anyone but the owner, even a project member", %{
      conn: conn,
      project: project,
      credential: credential
    } do
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :admin)

      for id <- [credential.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> with_pat(member)
        |> get(~p"/api/credentials/#{id}/environments")
        |> assert_problem(403, :forbidden)
      end
    end

    test "is open to the service account", %{
      conn: conn,
      credential: credential
    } do
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      assert conn
             |> get(~p"/api/credentials/#{credential.id}/environments")
             |> json_response(200)
             |> names() == ["main", "staging"]
    end
  end

  describe "setting an environment" do
    test "creates one with 201, then replaces it with 200", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      created =
        conn
        |> with_pat(owner)
        |> put(
          ~p"/api/credentials/#{credential.id}/environments/prod",
          Jason.encode!(%{"body" => %{"password" => "p1"}})
        )
        |> json_response(201)

      assert created["data"]["name"] == "prod"
      refute Map.has_key?(created["data"], "body")

      assert Credentials.get_credential_body(credential.id, "prod").body ==
               %{"password" => "p1"}

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> with_pat(owner)
      |> put(
        ~p"/api/credentials/#{credential.id}/environments/prod",
        Jason.encode!(%{"body" => %{"password" => "p2"}})
      )
      |> json_response(200)

      assert Credentials.get_credential_body(credential.id, "prod").body ==
               %{"password" => "p2"}

      assert main_body(credential.id) == %{"password" => "old"}
    end

    test "refuses a sixth environment, a bad name and a missing body", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      for name <- ~w(e3 e4 e5) do
        build_conn()
        |> put_req_header("content-type", "application/json")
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

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json")
      |> with_pat(owner)
      |> put(
        ~p"/api/credentials/#{credential.id}/environments/Bad!",
        Jason.encode!(%{"other" => 1})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/other",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "path" => "name",
          "code" => "exceeds_limit",
          "detail" => "a credential has at most 5 environments"
        },
        %{
          "path" => "name",
          "code" => "format",
          "detail" =>
            "must be lowercase letters, digits, - and _, at most 32 characters"
        },
        %{
          "pointer" => "#/body",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "refuses a credential scheduled for deletion", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      scheduled_for_deletion(credential)

      conn
      |> with_pat(owner)
      |> put(
        ~p"/api/credentials/#{credential.id}/environments/prod",
        Jason.encode!(%{"body" => %{}})
      )
      |> assert_problem(409, :scheduled_for_deletion)
    end
  end

  describe "deleting an environment" do
    test "deletes it, 404 for one that doesn't exist, and keeps the last", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/staging")
      |> response(204)

      refute Credentials.get_credential_body(credential.id, "staging")

      build_conn()
      |> put_req_header("accept", "application/json")
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/staging")
      |> assert_problem(404, :not_found)

      build_conn()
      |> put_req_header("accept", "application/json")
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/environments/main")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "name",
          "code" => "required",
          "detail" => "a credential keeps at least one environment"
        }
      ])

      assert Credentials.get_credential_body(credential.id, "main")
    end
  end
end
