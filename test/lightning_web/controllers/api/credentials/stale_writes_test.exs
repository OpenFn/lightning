defmodule LightningWeb.API.Credentials.StaleWritesTest do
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

    credential = existing_credential(owner, project)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json")
       |> with_pat(owner),
     owner: owner,
     credential: credential}
  end

  defp delete_mid_write(credential) do
    after_first_query("credential_bodies", credential.id, fn id ->
      for child <- ~w(credential_bodies project_credentials) do
        Repo.query!("DELETE FROM #{child} WHERE credential_id = $1", [id])
      end

      Repo.query!("DELETE FROM credentials WHERE id = $1", [id])
    end)
  end

  test "an environment set while another request deletes the credential is a concurrent edit",
       %{conn: conn, credential: credential} do
    delete_mid_write(credential)

    conn
    |> put(
      ~p"/api/credentials/#{credential.id}/environments/production",
      Jason.encode!(%{"body" => %{"password" => "x"}})
    )
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(credential)
  end

  test "a link made while another request deletes the credential is a concurrent edit",
       %{conn: conn, owner: owner, credential: credential} do
    project =
      insert(:project, project_users: [%{user_id: owner.id, role: :editor}])

    after_first_query("project_credentials", credential.id, fn id ->
      for child <- ~w(credential_bodies project_credentials) do
        Repo.query!("DELETE FROM #{child} WHERE credential_id = $1", [id])
      end

      Repo.query!("DELETE FROM credentials WHERE id = $1", [id])
    end)

    conn
    |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
    |> assert_problem(409, :concurrent_edit, [])

    refute Repo.reload(credential)
  end
end
