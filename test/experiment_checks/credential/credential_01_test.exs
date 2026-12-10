defmodule LightningWeb.ExperimentChecks.Credential.Credential01Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Lightning.AdaptorTestHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Credentials.Credential
  alias Lightning.Repo

  @secret "s3cr3t-never-returned"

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

  defp body(attrs) do
    Map.merge(
      %{
        "name" => "Acme DHIS2",
        "schema" => "raw",
        "credential_bodies" => [
          %{"name" => "main", "body" => %{"password" => @secret}}
        ]
      },
      attrs
    )
  end

  @tag story: "CREDENTIAL-01", story_line: "story"
  test "CREDENTIAL-01 story a user can create a credential" do
    user = insert(:user)

    conn = pat(user) |> send_json(:post, "/api/credentials", body(%{}))

    assert conn.status == 201
    resp = Jason.decode!(conn.resp_body)
    assert resp["errors"] == %{}
    assert resp["credential"]["name"] == "Acme DHIS2"
    assert resp["credential"]["schema"] == "raw"
    assert resp["credential"]["user_id"] == user.id
    refute conn.resp_body =~ @secret

    assert %Credential{user_id: user_id, name: "Acme DHIS2"} =
             Repo.get(Credential, resp["credential"]["id"])

    assert user_id == user.id
  end

  @tag story: "CREDENTIAL-01", story_line: "scen:actor.service_account"
  test "CREDENTIAL-01 scen:actor.service_account the service account can create one owned by another user" do
    owner = insert(:user)
    id = Ecto.UUID.generate()

    conn =
      sa(["credentials:write"])
      |> send_json(
        :put,
        "/api/credentials/#{id}",
        body(%{"owner" => owner.email})
      )

    assert conn.status == 201
    resp = Jason.decode!(conn.resp_body)
    assert resp["credential"]["id"] == id
    assert resp["credential"]["user_id"] == owner.id
    assert Repo.get(Credential, id).user_id == owner.id
  end

  describe "with a credential schema" do
    setup :isolated_adaptors

    @tag story: "CREDENTIAL-01", story_line: "req:1"
    test "CREDENTIAL-01 req:1 fields come from the chosen adaptor's schema" do
      seed_credential_schema("postgresql")
      user = insert(:user)

      conn =
        pat(user)
        |> send_json(
          :post,
          "/api/credentials",
          body(%{
            "schema" => "postgresql",
            "credential_bodies" => [
              %{"name" => "main", "body" => %{"host" => "acme", "port" => 5432}}
            ]
          })
        )

      problem = assert_problem(conn, 422, :invalid)

      pointers =
        problem
        |> Map.get("errors", [])
        |> Enum.map(&{&1["pointer"], &1["code"]})

      assert {"#/credential_bodies/0/body/database", "required"} in pointers
      assert Repo.all(Credential) |> Enum.filter(&(&1.user_id == user.id)) == []
    end
  end

  @tag story: "CREDENTIAL-01", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-01 cross:auth.missing_grant a token without credentials:write is refused" do
    owner = insert(:user)
    id = Ecto.UUID.generate()

    sa(["collections:write"])
    |> send_json(:put, "/api/credentials/#{id}", body(%{"owner" => owner.email}))
    |> assert_refused_for_scope("credentials:write")

    refute Repo.get(Credential, id)
  end
end
