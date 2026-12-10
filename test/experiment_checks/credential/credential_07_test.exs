defmodule LightningWeb.ExperimentChecks.Credential.Credential07Test do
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

  defp owned_by(owner, attrs \\ []) do
    insert(
      :credential,
      Keyword.merge([user: owner, name: "Original", schema: "raw"], attrs)
    )
    |> with_body(%{name: "main", body: %{"password" => "old"}})
  end

  @tag story: "CREDENTIAL-07", story_line: "story"
  test "CREDENTIAL-07 story the credential owner can edit a credential" do
    owner = insert(:user)
    credential = owned_by(owner)

    conn =
      pat(owner)
      |> send_json(
        :put,
        "/api/credentials/#{credential.id}",
        cred_body(%{"name" => "Renamed"})
      )

    assert conn.status == 200
    assert Jason.decode!(conn.resp_body)["credential"]["name"] == "Renamed"
    assert Repo.get(Credential, credential.id).name == "Renamed"
  end

  @tag story: "CREDENTIAL-07", story_line: "scen:actor.superuser"
  test "CREDENTIAL-07 scen:actor.superuser a superuser is refused unless they own it" do
    superuser = insert(:user, role: :superuser)
    someone_elses = owned_by(insert(:user))
    their_own = owned_by(superuser, name: "Mine")

    pat(superuser)
    |> send_json(
      :put,
      "/api/credentials/#{someone_elses.id}",
      cred_body(%{"name" => "Renamed"})
    )
    |> assert_problem(403, :forbidden, [])

    assert Repo.get(Credential, someone_elses.id).name == "Original"

    conn =
      pat(superuser)
      |> send_json(
        :put,
        "/api/credentials/#{their_own.id}",
        cred_body(%{"name" => "Mine too"})
      )

    assert conn.status == 200
    assert Repo.get(Credential, their_own.id).name == "Mine too"
  end

  @tag story: "CREDENTIAL-07", story_line: "scen:actor.service_account"
  test "CREDENTIAL-07 scen:actor.service_account the service account may edit it" do
    owner = insert(:user)
    credential = owned_by(owner)

    conn =
      sa(["credentials:write"])
      |> send_json(
        :put,
        "/api/credentials/#{credential.id}",
        cred_body(%{"name" => "Renamed", "owner" => owner.email})
      )

    assert conn.status == 200
    assert Repo.get(Credential, credential.id).name == "Renamed"
    assert Repo.get(Credential, credential.id).user_id == owner.id
  end

  @tag story: "CREDENTIAL-07", story_line: "scen:record.scheduled_for_deletion"
  test "CREDENTIAL-07 scen:record.scheduled_for_deletion editing a credential being deleted is refused" do
    owner = insert(:user)
    credential = owned_by(owner, scheduled_deletion: now())

    pat(owner)
    |> send_json(
      :put,
      "/api/credentials/#{credential.id}",
      cred_body(%{"name" => "Renamed"})
    )
    |> assert_problem(409, :scheduled_for_deletion, [])

    assert Repo.get(Credential, credential.id).name == "Original"
  end

  @tag story: "CREDENTIAL-07", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-07 cross:auth.missing_grant a token without credentials:write is refused" do
    owner = insert(:user)
    credential = owned_by(owner)

    sa(["projects:write"])
    |> send_json(
      :put,
      "/api/credentials/#{credential.id}",
      cred_body(%{"name" => "Renamed", "owner" => owner.email})
    )
    |> assert_refused_for_scope("credentials:write")

    assert Repo.get(Credential, credential.id).name == "Original"
  end
end
