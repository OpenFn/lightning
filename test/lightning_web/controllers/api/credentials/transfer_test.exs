defmodule LightningWeb.API.Credentials.TransferTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers
  import Swoosh.TestAssertions

  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    recipient = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user_id: owner.id, role: :owner},
          %{user_id: recipient.id, role: :viewer}
        ]
      )

    credential = existing_credential(owner, project)

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: owner,
     recipient: recipient,
     project: project,
     credential: credential}
  end

  defp transfer(conn, user, credential, email),
    do:
      conn
      |> with_pat(user)
      |> put(
        ~p"/api/credentials/#{credential.id}/transfer",
        Jason.encode!(%{"recipient" => email})
      )

  describe "starting a transfer" do
    test "marks it pending and emails the owner to confirm; ownership stays", %{
      conn: conn,
      owner: owner,
      recipient: recipient,
      credential: credential
    } do
      conn = transfer(conn, owner, credential, recipient.email)

      assert %{"transfer_status" => "pending", "user_id" => user_id} =
               json_response(conn, 200)["credential"]

      assert user_id == owner.id
      assert Repo.reload(credential).user_id == owner.id

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == owner.email
      end)
    end

    test "refuses a recipient with no account, or without every project", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      transfer(conn, owner, credential, "nobody@example.com")
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/recipient",
          "code" => "not_found",
          "detail" => "User does not exist"
        }
      ])

      outsider = insert(:user)

      transfer(conn, owner, credential, outsider.email)
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/recipient",
          "code" => "no_access",
          "detail" =>
            "User doesn't have access to these projects: #{project.name}"
        }
      ])

      assert Repo.reload(credential).transfer_status == nil
    end

    test "anyone but the owner is refused, the service account included", %{
      conn: conn,
      project: project,
      recipient: recipient,
      credential: credential
    } do
      admin = insert(:user)
      insert(:project_user, project: project, user: admin, role: :admin)
      superuser = insert(:user, role: :superuser)

      for user <- [admin, superuser],
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        transfer(conn, user, %{id: id}, recipient.email)
        |> assert_problem(403, :forbidden, [])
      end

      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      sa_conn
      |> put(
        ~p"/api/credentials/#{credential.id}/transfer",
        Jason.encode!(%{"recipient" => recipient.email})
      )
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "cancelling a transfer" do
    test "revokes a pending transfer", %{
      conn: conn,
      owner: owner,
      recipient: recipient,
      credential: credential
    } do
      transfer(conn, owner, credential, recipient.email) |> json_response(200)

      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/transfer")

      assert json_response(conn, 200)["credential"]["transfer_status"] == nil
      assert Repo.reload(credential).transfer_status == nil
    end

    test "a credential with no pending transfer is not found", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/transfer")
      |> assert_problem(404, :not_found, [])
    end
  end
end
