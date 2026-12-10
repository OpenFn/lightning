defmodule LightningWeb.API.Credentials.OauthClientsTest do
  @moduledoc """
  Registering an OAuth client for others to authorise against: shared with
  projects by its owner, or made global by a superuser.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.OauthClients

  setup %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :editor}])

    {:ok,
     conn:
       conn
       |> put_req_header("accept", "application/json")
       |> put_req_header("content-type", "application/json"),
     owner: owner,
     project: project}
  end

  defp put_client(conn, id, body),
    do: put(conn, ~p"/api/oauth_clients/#{id}", Jason.encode!(body))

  defp body(attrs \\ %{}),
    do:
      Map.merge(
        %{
          "name" => "Google Sheets",
          "client_id" => "1234.apps",
          "client_secret" => "shh-secret",
          "authorization_endpoint" => "https://accounts.example.com/auth",
          "token_endpoint" => "https://oauth2.example.com/token",
          "mandatory_scopes" => "openid,email"
        },
        attrs
      )

  test "registers a client under the id, shared with a project, never returning the secret",
       %{conn: conn, owner: owner, project: project} do
    id = Ecto.UUID.generate()

    data =
      conn
      |> with_pat(owner)
      |> put_client(id, body(%{"project_ids" => [project.id]}))
      |> json_response(201)
      |> Map.fetch!("data")

    assert data["id"] == id
    assert data["user_id"] == owner.id
    assert data["project_ids"] == [project.id]
    assert data["global"] == false
    refute Map.has_key?(data, "client_secret")
    refute inspect(data) =~ "shh-secret"

    assert [%{"id" => ^id}] =
             build_conn()
             |> with_pat(
               insert(:user)
               |> tap(
                 &insert(:project_user,
                   project: project,
                   user: &1,
                   role: :viewer
                 )
               )
             )
             |> get(~p"/api/projects/#{project.id}/oauth_clients")
             |> json_response(200)
             |> Map.fetch!("data")
  end

  test "a replace keeps the secret when it is left out", %{
    conn: conn,
    owner: owner
  } do
    id = Ecto.UUID.generate()

    conn |> with_pat(owner) |> put_client(id, body()) |> json_response(201)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> with_pat(owner)
    |> put_client(
      id,
      body(%{"name" => "Renamed"}) |> Map.delete("client_secret")
    )
    |> json_response(200)

    client = OauthClients.get_client(id)
    assert client.name == "Renamed"
    assert client.client_secret == "shh-secret"
  end

  test "only a superuser may make a client global; it then lists in every project",
       %{conn: conn, owner: owner} do
    conn
    |> with_pat(owner)
    |> put_client(Ecto.UUID.generate(), body(%{"global" => true}))
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/global",
        "code" => "not_allowed",
        "detail" => "only a superuser may make a client global"
      }
    ])

    superuser = insert(:user, role: :superuser)
    id = Ecto.UUID.generate()

    assert build_conn()
           |> put_req_header("content-type", "application/json")
           |> with_pat(superuser)
           |> put_client(id, body(%{"global" => true}))
           |> json_response(201)
           |> get_in(["data", "global"])

    elsewhere = insert(:project, project_users: [%{user: owner, role: :viewer}])

    assert [%{"id" => ^id}] =
             build_conn()
             |> with_pat(owner)
             |> get(~p"/api/projects/#{elsewhere.id}/oauth_clients")
             |> json_response(200)
             |> Map.fetch!("data")
  end

  test "refuses a project where the owner isn't an editor", %{
    conn: conn,
    owner: owner
  } do
    viewing = insert(:project, project_users: [%{user: owner, role: :viewer}])
    hidden = insert(:project)

    conn
    |> with_pat(owner)
    |> put_client(
      Ecto.UUID.generate(),
      body(%{"project_ids" => [viewing.id, hidden.id]})
    )
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/project_ids/0",
        "code" => "no_access",
        "detail" => "you may not link a client to this project"
      },
      %{
        "pointer" => "#/project_ids/1",
        "code" => "not_found",
        "detail" => "names nothing you can see"
      }
    ])
  end

  test "someone else's client can't be replaced or deleted", %{
    conn: conn,
    owner: owner
  } do
    id = Ecto.UUID.generate()
    conn |> with_pat(owner) |> put_client(id, body()) |> json_response(201)
    other = insert(:user)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json")
    |> with_pat(other)
    |> put_client(id, body(%{"name" => "Mine now"}))
    |> assert_problem(403, :forbidden)

    for target <- [id, Ecto.UUID.generate(), "nope"] do
      build_conn()
      |> put_req_header("accept", "application/json")
      |> with_pat(other)
      |> delete(~p"/api/oauth_clients/#{target}")
      |> assert_problem(403, :forbidden)
    end

    assert OauthClients.get_client(id).name == "Google Sheets"
  end

  test "the owner deletes it", %{conn: conn, owner: owner} do
    id = Ecto.UUID.generate()
    conn |> with_pat(owner) |> put_client(id, body()) |> json_response(201)

    build_conn()
    |> with_pat(owner)
    |> delete(~p"/api/oauth_clients/#{id}")
    |> response(204)

    refute OauthClients.get_client(id)
  end

  test "lists your own clients", %{conn: conn, owner: owner} do
    id = Ecto.UUID.generate()
    conn |> with_pat(owner) |> put_client(id, body()) |> json_response(201)

    assert [%{"id" => ^id}] =
             build_conn()
             |> with_pat(owner)
             |> get(~p"/api/oauth_clients")
             |> json_response(200)
             |> Map.fetch!("data")
  end

  test "the service account lists a project's clients but may not write one", %{
    conn: conn,
    project: project
  } do
    {sa, _account} = with_service_account(conn, ["credentials:write"])

    assert sa
           |> get(~p"/api/projects/#{project.id}/oauth_clients")
           |> json_response(200) == %{"data" => []}

    {sa, _account} = with_service_account(build_conn(), ["credentials:write"])

    sa
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json")
    |> put_client(Ecto.UUID.generate(), body())
    |> assert_problem(403, :forbidden)
  end
end
