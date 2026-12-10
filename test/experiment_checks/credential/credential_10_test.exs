defmodule LightningWeb.ExperimentChecks.Credential.Credential10Test do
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

  alias Lightning.Credentials.KeychainCredential
  alias Lightning.Projects.ProjectCredential

  import Ecto.Query

  defp keychain_body(attrs) do
    Map.merge(%{"name" => "Per-district DHIS2", "path" => "$.district"}, attrs)
  end

  defp linked_credential(project),
    do:
      insert(:credential,
        user: insert(:user),
        project_credentials: [%{project_id: project.id}]
      )

  @tag story: "CREDENTIAL-10", story_line: "story"
  test "CREDENTIAL-10 story an admin can create a keychain credential that picks a credential per run" do
    admin = insert(:user)
    project = insert(:project, project_users: [%{user: admin, role: :admin}])
    default = linked_credential(project)
    id = Ecto.UUID.generate()

    conn =
      pat(admin)
      |> send_json(
        :put,
        "/api/projects/#{project.id}/keychain_credentials/#{id}",
        keychain_body(%{"default_credential_id" => default.id})
      )

    assert conn.status == 201

    assert %KeychainCredential{project_id: project_id, path: "$.district"} =
             Repo.get(KeychainCredential, id)

    assert project_id == project.id
  end

  @tag story: "CREDENTIAL-10", story_line: "scen:actor.support"
  test "CREDENTIAL-10 scen:actor.support a support user may, without being a collaborator" do
    support = insert(:user, support_user: true)
    project = insert(:project, allow_support_access: true)
    id = Ecto.UUID.generate()

    conn =
      pat(support)
      |> send_json(
        :put,
        "/api/projects/#{project.id}/keychain_credentials/#{id}",
        keychain_body(%{})
      )

    assert conn.status == 201
    assert Repo.get(KeychainCredential, id).project_id == project.id
  end

  @tag story: "CREDENTIAL-10", story_line: "req:1"
  test "CREDENTIAL-10 req:1 chooses by a path in the run's input, with a default linked to the project" do
    admin = insert(:user)
    project = insert(:project, project_users: [%{user: admin, role: :admin}])
    default = linked_credential(project)
    not_linked = insert(:credential, user: insert(:user))

    refused_id = Ecto.UUID.generate()

    problem =
      pat(admin)
      |> send_json(
        :put,
        "/api/projects/#{project.id}/keychain_credentials/#{refused_id}",
        keychain_body(%{"default_credential_id" => not_linked.id})
      )
      |> assert_problem(422, :invalid)

    assert Enum.any?(
             Map.get(problem, "errors", []),
             &(&1["pointer"] == "#/default_credential_id")
           )

    refute Repo.get(KeychainCredential, refused_id)

    id = Ecto.UUID.generate()

    conn =
      pat(admin)
      |> send_json(
        :put,
        "/api/projects/#{project.id}/keychain_credentials/#{id}",
        keychain_body(%{
          "path" => "$.data.district_code",
          "default_credential_id" => default.id
        })
      )

    assert conn.status == 201
    stored = Repo.get(KeychainCredential, id)
    assert stored.path == "$.data.district_code"
    assert stored.default_credential_id == default.id
  end

  @tag story: "CREDENTIAL-10", story_line: "req:2"
  test "CREDENTIAL-10 req:2 two credentials in a project or its sandboxes cannot share an external ID" do
    owner = insert(:user)
    parent = insert(:project, project_users: [%{user: owner, role: :owner}])

    sandbox =
      insert(:project,
        parent_id: parent.id,
        project_users: [%{user: owner, role: :owner}]
      )

    insert(:credential,
      user: insert(:user),
      external_id: "district-42",
      project_credentials: [%{project_id: sandbox.id}]
    )

    clashing = insert(:credential, user: owner, external_id: "district-42")

    problem =
      pat(owner)
      |> put("/api/projects/#{parent.id}/credentials/#{clashing.id}")
      |> assert_problem(422, :invalid)

    assert Enum.any?(Map.get(problem, "errors", []), &(&1["code"] == "taken"))

    refute Repo.exists?(
             from pc in ProjectCredential,
               where: pc.credential_id == ^clashing.id
           )
  end

  @tag story: "CREDENTIAL-10", story_line: "cross:role.none"
  test "CREDENTIAL-10 cross:role.none a non-collaborator gets the same answer as for a missing project" do
    stranger = insert(:user)
    project = insert(:project)
    id = Ecto.UUID.generate()

    existing =
      pat(stranger)
      |> send_json(
        :put,
        "/api/projects/#{project.id}/keychain_credentials/#{id}",
        keychain_body(%{})
      )
      |> assert_problem(403, :forbidden, [])

    missing =
      pat(stranger)
      |> send_json(
        :put,
        "/api/projects/#{Ecto.UUID.generate()}/keychain_credentials/#{id}",
        keychain_body(%{})
      )
      |> assert_problem(403, :forbidden, [])

    assert existing == missing
    refute Repo.get(KeychainCredential, id)
  end

  @tag story: "CREDENTIAL-10", story_line: "cross:auth.mfa_missing"
  test "CREDENTIAL-10 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused" do
    admin = insert(:user)

    project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: admin, role: :admin}]
      )

    id = Ecto.UUID.generate()

    pat(admin)
    |> send_json(
      :put,
      "/api/projects/#{project.id}/keychain_credentials/#{id}",
      keychain_body(%{})
    )
    |> assert_problem(403, :forbidden, [])

    refute Repo.get(KeychainCredential, id)
  end

  @tag story: "CREDENTIAL-10", story_line: "cross:project.scheduled_for_deletion"
  test "CREDENTIAL-10 cross:project.scheduled_for_deletion a project being deleted is refused" do
    admin = insert(:user)

    project =
      insert(:project,
        scheduled_deletion: now(),
        project_users: [%{user: admin, role: :admin}]
      )

    id = Ecto.UUID.generate()

    pat(admin)
    |> send_json(
      :put,
      "/api/projects/#{project.id}/keychain_credentials/#{id}",
      keychain_body(%{})
    )
    |> assert_problem(409, :scheduled_for_deletion, [])

    refute Repo.get(KeychainCredential, id)
  end

  @tag story: "CREDENTIAL-10", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-10 cross:auth.missing_grant a token without credentials:write is refused" do
    project = insert(:project)
    id = Ecto.UUID.generate()

    sa(["projects:write"])
    |> send_json(
      :put,
      "/api/projects/#{project.id}/keychain_credentials/#{id}",
      keychain_body(%{})
    )
    |> assert_refused_for_scope("credentials:write")

    refute Repo.get(KeychainCredential, id)
  end
end
