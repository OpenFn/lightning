defmodule LightningWeb.ExperimentChecks.Credential.Credential02Test do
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

  alias Lightning.Credentials.OauthClient

  defp client_body(attrs) do
    Map.merge(
      %{
        "name" => "Google Sheets",
        "client_id" => "1234.apps.example.com",
        "client_secret" => "client-s3cr3t-never-returned",
        "authorization_endpoint" => "https://auth.example.com/authorize",
        "token_endpoint" => "https://auth.example.com/token",
        "mandatory_scopes" => "openid,email",
        "optional_scopes" => ""
      },
      attrs
    )
  end

  @tag story: "CREDENTIAL-02", story_line: "story"
  test "CREDENTIAL-02 story a user can register an OAuth client for others to authorise against" do
    user = insert(:user)
    id = Ecto.UUID.generate()

    conn =
      pat(user) |> send_json(:put, "/api/oauth_clients/#{id}", client_body(%{}))

    assert conn.status == 201
    refute conn.resp_body =~ "client-s3cr3t-never-returned"

    assert %OauthClient{user_id: owner_id, name: "Google Sheets"} =
             Repo.get(OauthClient, id)

    assert owner_id == user.id

    list = pat(user) |> get("/api/oauth_clients")
    assert list.status == 200
    assert id in ids_in(Jason.decode!(list.resp_body))
    refute list.resp_body =~ "client-s3cr3t-never-returned"
  end

  @tag story: "CREDENTIAL-02", story_line: "req:1"
  test "CREDENTIAL-02 req:1 can be shared with projects, or made global by a superuser" do
    editor = insert(:user)
    member = insert(:user)
    elsewhere = insert(:user)
    superuser = insert(:user, role: :superuser)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: member, role: :viewer}
        ]
      )

    other = insert(:project, project_users: [%{user: elsewhere, role: :viewer}])

    shared_id = Ecto.UUID.generate()

    conn =
      pat(editor)
      |> send_json(
        :put,
        "/api/oauth_clients/#{shared_id}",
        client_body(%{"project_ids" => [project.id]})
      )

    assert conn.status == 201

    global_id = Ecto.UUID.generate()

    conn =
      pat(superuser)
      |> send_json(
        :put,
        "/api/oauth_clients/#{global_id}",
        client_body(%{"name" => "Global client", "global" => true})
      )

    assert conn.status == 201
    assert Repo.get(OauthClient, global_id).global == true

    in_project = pat(member) |> get("/api/projects/#{project.id}/oauth_clients")
    assert in_project.status == 200
    assert shared_id in ids_in(Jason.decode!(in_project.resp_body))
    assert global_id in ids_in(Jason.decode!(in_project.resp_body))

    in_other = pat(elsewhere) |> get("/api/projects/#{other.id}/oauth_clients")
    assert in_other.status == 200
    assert global_id in ids_in(Jason.decode!(in_other.resp_body))
    refute shared_id in ids_in(Jason.decode!(in_other.resp_body))
  end

  @tag story: "CREDENTIAL-02", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-02 cross:auth.missing_grant a token without credentials:write is refused" do
    id = Ecto.UUID.generate()

    sa(["collections:write"])
    |> send_json(:put, "/api/oauth_clients/#{id}", client_body(%{}))
    |> assert_refused_for_scope("credentials:write")

    refute Repo.get(OauthClient, id)
  end
end
