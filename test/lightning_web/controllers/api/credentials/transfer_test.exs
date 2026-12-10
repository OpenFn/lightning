defmodule LightningWeb.API.Credentials.TransferTest do
  @moduledoc """
  Transferring a credential: the owner starts it, naming a recipient who can
  reach every linked project; it completes only when the owner confirms by
  email, and can be cancelled until then.
  """
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers
  import Swoosh.TestAssertions

  alias Lightning.Credentials

  setup %{conn: conn} do
    owner = insert(:user)
    recipient = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: recipient, role: :viewer}
        ]
      )

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: owner,
     recipient: recipient,
     project: project,
     credential: existing_credential(owner, project)}
  end

  defp start(conn, credential, body),
    do:
      put(
        conn,
        ~p"/api/credentials/#{credential.id}/transfer",
        Jason.encode!(body)
      )

  test "starts a pending transfer and emails the owner to confirm", %{
    conn: conn,
    owner: owner,
    recipient: recipient,
    credential: credential
  } do
    response =
      conn
      |> with_pat(owner)
      |> start(credential, %{"recipient" => recipient.email})
      |> json_response(200)

    assert response["credential"]["transfer_status"] == "pending"
    assert response["credential"]["user_id"] == owner.id
    assert Credentials.get_credential(credential.id).user_id == owner.id
    assert_email_sent(to: Swoosh.Email.Recipient.format(owner))
  end

  test "refuses a recipient without access to every linked project, or unknown",
       %{owner: owner, credential: credential} do
    outsider = insert(:user)

    for {email, code, detail} <- [
          {outsider.email, "no_access",
           "is not a member of every project the credential is linked to"},
          {"nobody@example.com", "not_found", "names no user"},
          {owner.email, "not_allowed", "can't be you"}
        ] do
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> with_pat(owner)
      |> start(credential, %{"recipient" => email})
      |> assert_problem(422, :invalid, [
        %{"pointer" => "#/recipient", "code" => code, "detail" => detail}
      ])
    end

    assert Credentials.get_credential(credential.id).transfer_status == nil
  end

  test "is refused to anyone but the owner, and to the service account", %{
    conn: conn,
    recipient: recipient,
    credential: credential
  } do
    conn
    |> with_pat(recipient)
    |> start(credential, %{"recipient" => recipient.email})
    |> assert_problem(403, :forbidden)

    {sa_conn, _account} =
      with_service_account(build_conn(), ["credentials:write"])

    sa_conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> start(credential, %{"recipient" => recipient.email})
    |> assert_problem(403, :forbidden)
  end

  test "cancels a pending transfer, and 404s when none is pending", %{
    conn: conn,
    owner: owner,
    recipient: recipient,
    credential: credential
  } do
    conn
    |> with_pat(owner)
    |> start(credential, %{"recipient" => recipient.email})
    |> json_response(200)

    response =
      build_conn()
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/transfer")
      |> json_response(200)

    assert response["credential"]["transfer_status"] == nil

    build_conn()
    |> put_req_header("accept", "application/json")
    |> with_pat(owner)
    |> delete(~p"/api/credentials/#{credential.id}/transfer")
    |> assert_problem(404, :not_found)
  end

  test "answers 501 when the instance doesn't allow transfers", %{
    conn: conn,
    owner: owner,
    recipient: recipient,
    credential: credential
  } do
    previous = Application.fetch_env!(:lightning, LightningWeb)

    Application.put_env(
      :lightning,
      LightningWeb,
      Keyword.put(previous, :allow_credential_transfer, false)
    )

    on_exit(fn -> Application.put_env(:lightning, LightningWeb, previous) end)

    conn
    |> with_pat(owner)
    |> start(credential, %{"recipient" => recipient.email})
    |> assert_problem(501, :not_implemented)
  end
end
