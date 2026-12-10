defmodule LightningWeb.ExperimentChecks.Credential.Credential12Test do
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
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Workflows.Job

  import Ecto.Query

  @tag story: "CREDENTIAL-12", story_line: "story"
  test "CREDENTIAL-12 story the credential owner can delete a credential" do
    owner = insert(:user)
    credential = insert(:credential, user: owner)

    conn = pat(owner) |> delete("/api/credentials/#{credential.id}")

    assert conn.status == 204
    assert conn.resp_body == ""
    refute Repo.get(Credential, credential.id)
  end

  @tag story: "CREDENTIAL-12", story_line: "scen:actor.service_account"
  test "CREDENTIAL-12 scen:actor.service_account the service account is refused" do
    credential = insert(:credential, user: insert(:user))

    sa(["credentials:write"])
    |> delete("/api/credentials/#{credential.id}")
    |> assert_problem(403, :forbidden, [])

    assert Repo.get(Credential, credential.id)
  end

  @tag story: "CREDENTIAL-12", story_line: "req:1"
  test "CREDENTIAL-12 req:1 deletion is scheduled and can be cancelled, and unlinks projects and jobs at once" do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])
    credential = insert(:credential, user: owner)
    pc = insert(:project_credential, project: project, credential: credential)

    job =
      insert(:job,
        workflow: insert(:workflow, project: project),
        project_credential: pc
      )

    conn =
      pat(owner) |> put("/api/credentials/#{credential.id}/scheduled_deletion")

    assert conn.status == 200

    stored = Repo.get(Credential, credential.id)
    assert stored.scheduled_deletion

    refute Repo.exists?(
             from p in ProjectCredential,
               where: p.credential_id == ^credential.id
           )

    assert Repo.get(Job, job.id).project_credential_id == nil

    conn =
      pat(owner)
      |> delete("/api/credentials/#{credential.id}/scheduled_deletion")

    assert conn.status == 200

    stored = Repo.get(Credential, credential.id)
    assert stored.scheduled_deletion == nil
  end

  @tag story: "CREDENTIAL-12", story_line: "req:2"
  test "CREDENTIAL-12 req:2 immediate deletion is refused once runs have used it" do
    owner = insert(:user)
    credential = insert(:credential, user: owner)
    insert(:step, credential: credential)

    pat(owner)
    |> delete("/api/credentials/#{credential.id}")
    |> assert_problem(409, :in_use, [])

    assert Repo.get(Credential, credential.id)
  end

  @tag story: "CREDENTIAL-12", story_line: "cross:auth.missing_grant"
  test "CREDENTIAL-12 cross:auth.missing_grant a token without credentials:write is refused" do
    credential = insert(:credential, user: insert(:user))

    sa(["projects:write"])
    |> put("/api/credentials/#{credential.id}/scheduled_deletion")
    |> assert_refused_for_scope("credentials:write")

    assert Repo.get(Credential, credential.id).scheduled_deletion == nil
  end
end
