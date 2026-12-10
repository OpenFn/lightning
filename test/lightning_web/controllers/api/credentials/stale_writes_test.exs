defmodule LightningWeb.API.Credentials.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers

  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json")}
  end

  # Deletes the credential, as another request deleting it outright would.
  defp delete_mid_write(credential) do
    after_first_query("credentials", credential.id, fn id ->
      for child <- ~w(credential_bodies project_credentials) do
        Repo.query!("DELETE FROM #{child} WHERE credential_id = $1", [id])
      end

      Repo.query!("DELETE FROM credentials WHERE id = $1", [id])
    end)
  end

  test "setting an environment on a credential another request deletes answers 409 concurrent_edit",
       %{conn: conn} do
    owner = insert(:user)
    credential = existing_credential(owner, insert(:project))
    delete_mid_write(credential)

    conn
    |> with_pat(owner)
    |> put(
      ~p"/api/credentials/#{credential.id}/environments/staging",
      Jason.encode!(%{"body" => %{"password" => "new"}})
    )
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(credential)
  end

  test "linking a credential another request deletes answers 409 concurrent_edit",
       %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :editor}])

    credential =
      insert(:credential, user: owner)
      |> with_body(%{name: "main", body: %{"a" => "b"}})

    delete_mid_write(credential)

    conn
    |> with_pat(owner)
    |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(credential)
  end

  test "scheduling the deletion of a credential another request deletes answers 409 concurrent_edit",
       %{conn: conn} do
    owner = insert(:user)
    credential = existing_credential(owner, insert(:project))
    delete_mid_write(credential)

    conn
    |> with_pat(owner)
    |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(credential)
  end
end
