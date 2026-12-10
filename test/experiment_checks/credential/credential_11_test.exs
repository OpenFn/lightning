defmodule LightningWeb.ExperimentChecks.Credential.Credential11Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Repo, warn: false

  # Shared helpers; not every file uses each one.
  def __helpers__,
    do: [
      &json_conn/0,
      &pat/1,
      &sa/1,
      &send_json/4,
      &ids_in/1,
      &now/0,
      &cred_body/1
    ]

  defp json_conn, do: put_req_header(build_conn(), "accept", "application/json")

  defp pat(user),
    do:
      put_req_header(
        json_conn(),
        "authorization",
        "Bearer " <> Lightning.Accounts.generate_api_token(user)
      )

  defp sa(scopes) do
    {conn, _account} = with_service_account(json_conn(), scopes)
    conn
  end

  defp send_json(conn, verb, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, verb, path, Jason.encode!(body))
  end

  # Every "id" anywhere in a decoded body, so a check doesn't depend on the
  # list's wrapper key.
  defp ids_in(%{} = map) do
    own = if is_binary(map["id"]), do: [map["id"]], else: []
    own ++ Enum.flat_map(Map.values(map), &ids_in/1)
  end

  defp ids_in(list) when is_list(list), do: Enum.flat_map(list, &ids_in/1)
  defp ids_in(_), do: []

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp cred_body(attrs) do
    Map.merge(
      %{
        "name" => "Acme DHIS2",
        "schema" => "raw",
        "credential_bodies" => [
          %{"name" => "main", "body" => %{"password" => "s3cr3t"}}
        ]
      },
      attrs
    )
  end

  alias Lightning.Credentials.Credential

  defp emails_to(address) do
    receive_all([])
    |> Enum.filter(fn email ->
      Enum.any?(email.to, fn {_name, to} -> to == address end)
    end)
  end

  defp receive_all(acc) do
    receive do
      {:email, %Swoosh.Email{} = email} -> receive_all([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The last path segment of the first link in an email, which carries the
  # confirmation token whatever page the link opens.
  defp token_in(%Swoosh.Email{} = email) do
    text = (email.text_body || "") <> " " <> (email.html_body || "")

    [_, token] =
      Regex.run(~r|https?://[^\s"<>]+/([A-Za-z0-9_\-\.=%]{16,})|, text)

    URI.decode(token)
  end

  defp setup_transfer do
    owner = insert(:user)
    recipient = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: recipient, role: :editor}
        ]
      )

    credential =
      insert(:credential,
        user: owner,
        project_credentials: [%{project_id: project.id}]
      )

    {owner, recipient, credential}
  end

  @tag story: "CREDENTIAL-11", story_line: "story"
  test "CREDENTIAL-11 story the credential owner can transfer a credential to another user" do
    {owner, recipient, credential} = setup_transfer()

    conn =
      pat(owner)
      |> send_json(:put, "/api/credentials/#{credential.id}/transfer", %{
        "recipient" => recipient.email
      })

    assert conn.status == 200
    assert Jason.decode!(conn.resp_body)["credential"]["id"] == credential.id

    stored = Repo.get(Credential, credential.id)
    assert stored.transfer_status == :pending
    assert stored.user_id == owner.id
  end

  @tag story: "CREDENTIAL-11", story_line: "req:1"
  test "CREDENTIAL-11 req:1 the receiver must have access to every project it is shared with" do
    owner = insert(:user)
    outsider = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    credential =
      insert(:credential,
        user: owner,
        project_credentials: [%{project_id: project.id}]
      )

    problem =
      pat(owner)
      |> send_json(:put, "/api/credentials/#{credential.id}/transfer", %{
        "recipient" => outsider.email
      })
      |> assert_problem(422, :invalid)

    assert Enum.any?(
             Map.get(problem, "errors", []),
             &(&1["pointer"] == "#/recipient" and &1["code"] == "no_access")
           )

    stored = Repo.get(Credential, credential.id)
    assert stored.transfer_status == nil
    assert stored.user_id == owner.id
  end

  @tag story: "CREDENTIAL-11", story_line: "req:2"
  test "CREDENTIAL-11 req:2 completes only when the owner confirms by email, emails the receiver, and can be revoked until then" do
    {owner, recipient, credential} = setup_transfer()
    start = %{"recipient" => recipient.email}

    # Started, then revoked before confirming.
    conn =
      pat(owner)
      |> send_json(:put, "/api/credentials/#{credential.id}/transfer", start)

    assert conn.status == 200
    assert [_ | _] = emails_to(owner.email)

    conn = pat(owner) |> delete("/api/credentials/#{credential.id}/transfer")
    assert conn.status == 200
    stored = Repo.get(Credential, credential.id)
    assert stored.transfer_status == nil
    assert stored.user_id == owner.id

    # Started again: nothing moves until the owner follows the emailed link.
    conn =
      pat(owner)
      |> send_json(:put, "/api/credentials/#{credential.id}/transfer", start)

    assert conn.status == 200
    owner_emails = emails_to(owner.email)
    assert [_ | _] = owner_emails
    assert Repo.get(Credential, credential.id).user_id == owner.id
    assert emails_to(recipient.email) == []

    token = owner_emails |> List.last() |> token_in()

    session = log_in_user(json_conn(), owner)

    csrf =
      case get(session, "/api/session") do
        %{status: 200, resp_body: body} ->
          get_in(Jason.decode!(body), ["data", "csrf_token"])

        _ ->
          nil
      end

    session = log_in_user(json_conn(), owner)

    session =
      if csrf, do: put_req_header(session, "x-csrf-token", csrf), else: session

    conn = put(session, "/api/confirmations/#{token}")
    assert conn.status == 200

    assert Jason.decode!(conn.resp_body) == %{
             "data" => %{"confirmed" => "credential_transfer"}
           }

    stored = Repo.get(Credential, credential.id)
    assert stored.user_id == recipient.id
    assert [_ | _] = emails_to(recipient.email)
  end
end
