defmodule LightningWeb.ExperimentChecks.Credential.Credential05Test do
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

  @tag story: "CREDENTIAL-05", story_line: "story"
  test "CREDENTIAL-05 story a user can list the credentials they own" do
    user = insert(:user)
    b = insert(:credential, user: user, name: "beta")
    a = insert(:credential, user: user, name: "Alpha")
    _theirs = insert(:credential, user: insert(:user), name: "aardvark")

    conn = pat(user) |> get("/api/credentials")

    assert conn.status == 200
    resp = Jason.decode!(conn.resp_body)
    assert resp["errors"] == %{}
    assert Enum.map(resp["credentials"], & &1["id"]) == [a.id, b.id]
  end

  @tag story: "CREDENTIAL-05", story_line: "req:1"
  test "CREDENTIAL-05 req:1 shows which projects each is shared with" do
    user = insert(:user)

    p1 =
      insert(:project,
        name: "malaria",
        project_users: [%{user: user, role: :editor}]
      )

    p2 =
      insert(:project,
        name: "nutrition",
        project_users: [%{user: user, role: :viewer}]
      )

    linked =
      insert(:credential,
        user: user,
        name: "linked",
        project_credentials: [%{project_id: p1.id}, %{project_id: p2.id}]
      )

    unlinked = insert(:credential, user: user, name: "unlinked")

    conn = pat(user) |> get("/api/credentials")
    assert conn.status == 200

    by_id =
      Map.new(Jason.decode!(conn.resp_body)["credentials"], &{&1["id"], &1})

    assert by_id[linked.id]["projects"] |> Enum.map(& &1["id"]) |> Enum.sort() ==
             Enum.sort([p1.id, p2.id])

    assert by_id[linked.id]["project_credentials"]
           |> Enum.map(& &1["project_id"])
           |> Enum.sort() == Enum.sort([p1.id, p2.id])

    assert by_id[unlinked.id]["projects"] == []
    assert by_id[unlinked.id]["project_credentials"] == []
  end

  @tag story: "CREDENTIAL-05", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-05 cross:auth.missing_grant a token without credentials:write is refused" do
    sa(["projects:write"])
    |> get("/api/credentials")
    |> assert_refused_for_scope("credentials:write")
  end
end
