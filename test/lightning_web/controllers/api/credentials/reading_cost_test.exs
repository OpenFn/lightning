defmodule LightningWeb.API.Credentials.ReadingCostTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import LightningWeb.ApiCredentialsHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "what reading loads" do
    test "listing and showing read no body and no OAuth client, which v2 never shows, so a body that can't be decrypted doesn't matter",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: user, role: :owner}]
        )

      credential =
        insert(:credential,
          user: user,
          name: "Acme DHIS2",
          oauth_client: build(:oauth_client),
          project_credentials: [%{project_id: project.id}]
        )
        |> with_body(%{name: "main"})

      Repo.query!(
        "UPDATE credential_bodies SET body = 'not ciphertext'::bytea WHERE credential_id = $1",
        [Ecto.UUID.dump!(credential.id)]
      )

      link = Repo.get_by!(ProjectCredential, credential_id: credential.id)

      record = %{
        "id" => credential.id,
        "name" => "Acme DHIS2",
        "schema" => "raw",
        "external_id" => nil,
        "user_id" => user.id,
        "project_credentials" => [
          %{
            "id" => link.id,
            "project_id" => project.id,
            "credential_id" => credential.id,
            "inserted_at" => DateTime.to_iso8601(link.inserted_at),
            "updated_at" => DateTime.to_iso8601(link.updated_at)
          }
        ],
        "projects" => [
          %{"id" => project.id, "name" => "acme", "description" => nil}
        ],
        "inserted_at" => DateTime.to_iso8601(credential.inserted_at),
        "updated_at" => DateTime.to_iso8601(credential.updated_at)
      }

      page = fn path ->
        url = "#{LightningWeb.Endpoint.url()}#{path}?page=1&page_size=10"

        %{
          "credentials" => [record],
          "errors" => %{},
          "links" => %{
            "self" => url,
            "first" => url,
            "last" => url,
            "next" => nil,
            "prev" => nil
          }
        }
      end

      for {path, expected} <- [
            {~p"/api/credentials", page.("/api/credentials")},
            {~p"/api/projects/#{project}/credentials",
             page.("/api/projects/#{project.id}/credentials")},
            {~p"/api/credentials/#{credential}",
             %{"credential" => record, "errors" => %{}}}
          ],
          source <- ["credential_bodies", "oauth_clients"] do
        assert count_queries(
                 fn -> conn |> get(path) |> json_response(200) end,
                 source
               ) == {expected, 0},
               "#{path} read #{source}"
      end
    end

    test "replacing reads no OAuth client, which v2 never shows",
         %{conn: conn, user: user} do
      credential =
        insert(:credential, user: user, oauth_client: build(:oauth_client))
        |> with_body(%{name: "main", body: %{"password" => "old"}})

      {response, oauth_client_queries} =
        count_queries(
          fn ->
            conn
            |> put_credential(credential.id, credential_body(%{}))
            |> json_response(200)
          end,
          "oauth_clients"
        )

      replaced = Repo.reload!(credential)

      assert {response, oauth_client_queries} ==
               {%{
                  "credential" => %{
                    "id" => credential.id,
                    "name" => "Acme DHIS2",
                    "schema" => "raw",
                    "external_id" => nil,
                    "user_id" => user.id,
                    "project_credentials" => [],
                    "projects" => [],
                    "inserted_at" => DateTime.to_iso8601(replaced.inserted_at),
                    "updated_at" => DateTime.to_iso8601(replaced.updated_at)
                  },
                  "errors" => %{}
                }, 0}
    end
  end
end
