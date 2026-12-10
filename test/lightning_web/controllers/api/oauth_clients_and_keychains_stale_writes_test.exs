defmodule LightningWeb.API.OauthClientsAndKeychainsStaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers

  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json")
       |> with_pat(owner),
     owner: owner,
     project: project}
  end

  test "a keychain replaced while another request deletes it is a concurrent edit",
       %{conn: conn, owner: owner, project: project} do
    keychain =
      insert(:keychain_credential,
        project: project,
        created_by: owner,
        path: "$.a"
      )

    after_first_query("keychain_credentials", keychain.id, fn id ->
      Repo.query!("DELETE FROM keychain_credentials WHERE id = $1", [id])
    end)

    conn
    |> put(
      ~p"/api/projects/#{project.id}/keychain_credentials/#{keychain.id}",
      Jason.encode!(%{"name" => "renamed", "path" => "$.b"})
    )
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(keychain)
  end

  test "an OAuth client replaced while another request deletes it is a concurrent edit",
       %{conn: conn, owner: owner} do
    client = insert(:oauth_client, user: owner)

    after_first_query("oauth_clients", client.id, fn id ->
      Repo.query!("DELETE FROM oauth_clients WHERE id = $1", [id])
    end)

    conn
    |> put(
      ~p"/api/oauth_clients/#{client.id}",
      Jason.encode!(%{"name" => "renamed"})
    )
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(client)
  end
end
