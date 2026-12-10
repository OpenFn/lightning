defmodule LightningWeb.ExperimentChecks.Credential.Credential08Test do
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

  alias Lightning.Credentials.CredentialBody

  import Ecto.Query

  defp env_names(credential_id),
    do:
      Repo.all(
        from b in CredentialBody,
          where: b.credential_id == ^credential_id,
          select: b.name,
          order_by: b.name
      )

  @tag story: "CREDENTIAL-08", story_line: "story"
  test "CREDENTIAL-08 story the credential owner can keep separate values per environment" do
    owner = insert(:user)

    credential =
      insert(:credential, user: owner, schema: "raw")
      |> with_body(%{name: "main", body: %{"password" => "main-value"}})

    conn =
      pat(owner)
      |> send_json(
        :put,
        "/api/credentials/#{credential.id}/environments/staging",
        %{"body" => %{"password" => "staging-value"}}
      )

    assert conn.status == 201
    refute conn.resp_body =~ "staging-value"
    assert env_names(credential.id) == ["main", "staging"]

    main =
      Repo.one!(
        from b in CredentialBody,
          where: b.credential_id == ^credential.id and b.name == "main"
      )

    staging =
      Repo.one!(
        from b in CredentialBody,
          where: b.credential_id == ^credential.id and b.name == "staging"
      )

    assert main.body == %{"password" => "main-value"}
    assert staging.body == %{"password" => "staging-value"}

    list = pat(owner) |> get("/api/credentials/#{credential.id}/environments")
    assert list.status == 200

    names =
      Jason.decode!(list.resp_body)["data"]
      |> Enum.map(& &1["name"])
      |> Enum.sort()

    assert names == ["main", "staging"]
    refute list.resp_body =~ "value"
  end

  @tag story: "CREDENTIAL-08", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-08 cross:auth.missing_grant a token without credentials:write is refused" do
    owner = insert(:user)

    credential =
      insert(:credential, user: owner, schema: "raw")
      |> with_body(%{name: "main", body: %{"password" => "main-value"}})

    sa(["projects:write"])
    |> send_json(
      :put,
      "/api/credentials/#{credential.id}/environments/staging",
      %{"body" => %{"password" => "staging-value"}}
    )
    |> assert_refused_for_scope("credentials:write")

    assert env_names(credential.id) == ["main"]
  end
end
