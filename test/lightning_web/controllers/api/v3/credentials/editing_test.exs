defmodule LightningWeb.API.V3.Credentials.EditingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials
  alias Lightning.Credentials.Credential
  alias Lightning.Repo

  defp as(conn, user),
    do:
      conn
      |> json_headers()
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp json_headers(conn),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

  defp edit(conn, id, attributes),
    do:
      patch(
        conn,
        ~p"/api/v3/credentials/#{id}",
        Jason.encode!(%{
          "data" => %{"type" => "credentials", "attributes" => attributes}
        })
      )

  defp main_body(id),
    do:
      Credentials.get_credential!(id) |> Credentials.preload_links() |> body_of()

  defp body_of(credential) do
    credential = Repo.preload(credential, :credential_bodies, force: true)

    Enum.find_value(
      credential.credential_bodies,
      &(&1.name == "main" && &1.body)
    )
  end

  setup do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    credential =
      insert(:credential,
        name: "dhis2",
        schema: "raw",
        user: owner,
        project_credentials: [%{project: project}]
      )
      |> with_body(%{name: "main", body: %{"token" => "old"}})

    %{owner: owner, project: project, credential: credential}
  end

  test "the owner edits the name and body, keeping the links", %{
    conn: conn,
    owner: owner,
    project: project,
    credential: credential
  } do
    response =
      conn
      |> as(owner)
      |> edit(credential.id, %{
        "name" => "dhis2-prod",
        "body" => %{"token" => "new"}
      })
      |> json_response(200)

    assert %{
             "data" => %{
               "type" => "credentials",
               "id" => id,
               "attributes" => %{"name" => "dhis2-prod", "schema" => "raw"},
               "relationships" => %{
                 "projects" => %{
                   "data" => [%{"type" => "projects", "id" => project_id}]
                 }
               }
             }
           } = response

    refute Map.has_key?(response["data"]["attributes"], "body")
    assert {id, project_id} == {credential.id, project.id}
    assert Repo.get(Credential, credential.id).name == "dhis2-prod"
    assert main_body(credential.id) == %{"token" => "new"}
  end

  test "the service account may edit any credential", %{
    conn: conn,
    credential: credential
  } do
    {conn, _account} = with_service_account(conn, ["credentials:write"])

    conn
    |> json_headers()
    |> edit(credential.id, %{"name" => "renamed"})
    |> json_response(200)

    assert Repo.get(Credential, credential.id).name == "renamed"
  end

  test "a superuser who doesn't own it, and any other non-owner, get 403 for an existing, unknown or malformed id",
       %{conn: conn, credential: credential} do
    for user <- [insert(:user, role: :superuser), insert(:user)],
        id <- [credential.id, Ecto.UUID.generate(), "nope"] do
      conn
      |> as(user)
      |> edit(id, %{"name" => "x"})
      |> assert_problem(403, :forbidden, [])
    end

    assert Repo.get(Credential, credential.id).name == "dhis2"
  end

  test "a credential scheduled for deletion answers 409", %{
    conn: conn,
    owner: owner,
    credential: credential
  } do
    credential
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    conn
    |> as(owner)
    |> edit(credential.id, %{"name" => "x"})
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  test "a body that isn't an object is 422 at the attribute", %{
    conn: conn,
    owner: owner,
    credential: credential
  } do
    conn
    |> as(owner)
    |> edit(credential.id, %{"body" => "secret"})
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/data/attributes/body",
        "code" => "type",
        "detail" => "is invalid"
      }
    ])
  end
end
