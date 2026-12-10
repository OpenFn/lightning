defmodule LightningWeb.API.Credentials.TransfersTest do
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Swoosh.TestAssertions

  alias Lightning.Credentials

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp put_transfer(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(~p"/api/credentials/#{id}/transfer", Jason.encode!(body))
  end

  describe "starting a transfer" do
    test "the owner starts one; it is pending and the owner is emailed to confirm",
         %{conn: conn} do
      owner = insert(:user)
      recipient = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: recipient, role: :viewer}
          ]
        )

      credential = existing_credential(owner, project)

      conn =
        conn
        |> with_pat(owner)
        |> put_transfer(credential.id, %{"recipient" => recipient.email})

      assert %{
               "credential" => %{
                 "transfer_status" => "pending",
                 "user_id" => user_id
               }
             } = json_response(conn, 200)

      assert user_id == owner.id

      assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == owner.email
      end)

      assert Credentials.get_credential(credential.id).user_id == owner.id
    end

    test "starting it again while pending changes nothing and sends no email",
         %{conn: conn} do
      owner = insert(:user)
      recipient = insert(:user)

      credential =
        insert(:credential, user: owner, transfer_status: :pending)
        |> with_body(%{name: "main", body: %{"a" => "b"}})

      conn
      |> with_pat(owner)
      |> put_transfer(credential.id, %{"recipient" => recipient.email})
      |> json_response(200)

      assert_no_email_sent()
    end

    test "a recipient who doesn't exist, or lacks a linked project, is a 422 at the recipient",
         %{conn: conn} do
      owner = insert(:user)
      outsider = insert(:user)

      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: owner, role: :owner}]
        )

      credential = existing_credential(owner, project)
      owner_conn = with_pat(conn, owner)

      for {recipient, entry} <- [
            {"nobody@example.com",
             %{
               "pointer" => "#/recipient",
               "code" => "not_found",
               "detail" => "User does not exist"
             }},
            {outsider.email,
             %{
               "pointer" => "#/recipient",
               "code" => "no_access",
               "detail" => "User doesn't have access to these projects: acme"
             }},
            {owner.email,
             %{
               "pointer" => "#/recipient",
               "code" => "not_allowed",
               "detail" => "You cannot transfer a credential to yourself"
             }}
          ] do
        owner_conn
        |> put_transfer(credential.id, %{"recipient" => recipient})
        |> assert_problem(422, :invalid, [entry])
      end

      assert Credentials.get_credential(credential.id).transfer_status == nil
    end

    test "an instance that doesn't allow transfers answers 501", %{conn: conn} do
      previous = Application.get_env(:lightning, LightningWeb)

      Application.put_env(
        :lightning,
        LightningWeb,
        Keyword.put(previous, :allow_credential_transfer, false)
      )

      on_exit(fn -> Application.put_env(:lightning, LightningWeb, previous) end)

      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn
      |> with_pat(owner)
      |> put_transfer(credential.id, %{"recipient" => insert(:user).email})
      |> assert_problem(501, :not_implemented, [])
    end
  end

  describe "cancelling a transfer" do
    test "the owner cancels a pending transfer", %{conn: conn} do
      owner = insert(:user)

      credential =
        insert(:credential, user: owner, transfer_status: :pending)
        |> with_body(%{name: "main", body: %{"a" => "b"}})

      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/transfer")

      assert %{"credential" => %{"transfer_status" => nil}} =
               json_response(conn, 200)
    end

    test "with no transfer pending it answers 404", %{conn: conn} do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/transfer")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "anyone but the owner, the service account included, gets 403", %{
      conn: conn
    } do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))
      {service_account, _} = with_service_account(conn, ["credentials:write"])

      for caller <- [
            with_pat(conn, insert(:user)),
            with_pat(conn, insert(:user, role: :superuser)),
            service_account
          ],
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> put_transfer(id, %{"recipient" => "a@example.com"})
        |> assert_problem(403, :forbidden, [])

        caller
        |> delete(~p"/api/credentials/#{id}/transfer")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
