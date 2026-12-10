defmodule LightningWeb.API.Credentials.KeychainCredentialsTest do
  @moduledoc """
  A project's keychain credentials: an admin (or a support user on a project
  that allows support) creates one that picks a credential per run by a path
  in the run's input, with a default.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials

  setup %{conn: conn} do
    admin = insert(:user)
    project = insert(:project, project_users: [%{user: admin, role: :admin}])

    default =
      insert(:credential,
        name: "Default DHIS2",
        user: admin,
        project_credentials: [%{project_id: project.id}]
      )

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     admin: admin,
     project: project,
     default: default}
  end

  defp put_keychain(conn, project_id, id, body),
    do:
      put(
        conn,
        ~p"/api/projects/#{project_id}/keychain_credentials/#{id}",
        Jason.encode!(body)
      )

  defp body(default),
    do: %{
      "name" => "Per district",
      "path" => "$.district",
      "default_credential_id" => default.id
    }

  test "an admin creates one under the id with 201, then replaces it with 200",
       %{conn: conn, admin: admin, project: project, default: default} do
    id = Ecto.UUID.generate()

    created =
      conn
      |> with_pat(admin)
      |> put_keychain(project.id, id, body(default))
      |> json_response(201)

    assert created["data"] == %{
             "id" => id,
             "project_id" => project.id,
             "name" => "Per district",
             "path" => "$.district",
             "default_credential_id" => default.id,
             "default_credential_name" => "Default DHIS2",
             "created_by" => %{"id" => admin.id, "email" => admin.email},
             "inserted_at" => created["data"]["inserted_at"],
             "updated_at" => created["data"]["updated_at"]
           }

    replaced =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> with_pat(admin)
      |> put_keychain(project.id, id, %{"path" => "$.region"})
      |> json_response(200)

    assert replaced["data"]["path"] == "$.region"
    assert Credentials.get_keychain_credential(id).path == "$.region"
  end

  test "a support user creates one on a project that allows support", %{
    conn: conn,
    default: default
  } do
    support = insert(:user, support_user: true)

    project =
      insert(:project,
        allow_support_access: true,
        project_credentials: [%{credential: default}]
      )

    conn
    |> with_pat(support)
    |> put_keychain(project.id, Ecto.UUID.generate(), body(default))
    |> json_response(201)
  end

  test "refuses a default not linked to the project and a bad path", %{
    conn: conn,
    admin: admin,
    project: project
  } do
    unlinked = insert(:credential, user: admin)
    id = Ecto.UUID.generate()

    conn
    |> with_pat(admin)
    |> put_keychain(project.id, id, %{
      "name" => "K",
      "path" => "district",
      "default_credential_id" => unlinked.id
    })
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/default_credential_id",
        "code" => "not_found",
        "detail" => "must belong to the same project"
      },
      %{
        "pointer" => "#/path",
        "code" => "format",
        "detail" => "JSONPath must start with '$'"
      }
    ])

    refute Credentials.get_keychain_credential(id)
  end

  test "who may reach it", %{
    conn: conn,
    project: project,
    default: default
  } do
    editor = insert(:user)
    insert(:project_user, project: project, user: editor, role: :editor)
    stranger = insert(:user)
    support = insert(:user, support_user: true)

    for caller <- [editor, stranger, support],
        project_id <- [project.id, Ecto.UUID.generate()] do
      conn
      |> with_pat(caller)
      |> put_keychain(project_id, Ecto.UUID.generate(), body(default))
      |> assert_problem(403, :forbidden)
    end

    assert Credentials.list_keychain_credentials_for_project(project) == []
  end

  test "an id held in another project is 409 id_taken", %{
    conn: conn,
    admin: admin,
    project: project,
    default: default
  } do
    other = insert(:keychain_credential, project: build(:project))

    conn
    |> with_pat(admin)
    |> put_keychain(project.id, other.id, body(default))
    |> assert_problem(409, :id_taken)
  end

  test "any member lists them; the service account too", %{
    conn: conn,
    admin: admin,
    project: project
  } do
    kc =
      insert(:keychain_credential,
        project: project,
        created_by: admin,
        name: "K"
      )

    viewer = insert(:user)
    insert(:project_user, project: project, user: viewer, role: :viewer)

    assert [%{"id" => id}] =
             conn
             |> with_pat(viewer)
             |> get(~p"/api/projects/#{project.id}/keychain_credentials")
             |> json_response(200)
             |> Map.fetch!("data")

    assert id == kc.id

    {sa, _account} =
      with_service_account(build_conn(), ["credentials:write"])

    assert [_one] =
             sa
             |> get(~p"/api/projects/#{project.id}/keychain_credentials")
             |> json_response(200)
             |> Map.fetch!("data")
  end

  test "an admin deletes one; a viewer may not", %{
    conn: conn,
    admin: admin,
    project: project
  } do
    kc = insert(:keychain_credential, project: project, created_by: admin)
    viewer = insert(:user)
    insert(:project_user, project: project, user: viewer, role: :viewer)

    conn
    |> with_pat(viewer)
    |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{kc.id}")
    |> assert_problem(403, :forbidden)

    build_conn()
    |> with_pat(admin)
    |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{kc.id}")
    |> response(204)

    refute Credentials.get_keychain_credential(kc.id)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> with_pat(admin)
    |> delete(~p"/api/projects/#{project.id}/keychain_credentials/#{kc.id}")
    |> assert_problem(404, :not_found)
  end
end
