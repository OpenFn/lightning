defmodule LightningWeb.API.Projects.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.SpecHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "showing, with a person's token" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "shows the project, linking to it without the request's query",
         %{conn: conn, project: project} do
      response =
        conn
        |> get(~p"/api/projects/#{project.id}?foo=bar")
        |> json_response(200)

      url = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"

      assert response == %{
               "data" => %{
                 "attributes" => %{
                   "name" => project.name,
                   "description" => nil,
                   "env" => "main",
                   "requires_mfa" => false,
                   "retention_policy" => "retain_all",
                   "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                   "updated_at" => DateTime.to_iso8601(project.updated_at)
                 },
                 "id" => project.id,
                 "links" => %{"self" => url},
                 "relationships" => %{},
                 "type" => "projects"
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end

    test "a sandbox shows its own env, or null when it has none",
         %{conn: conn, project: parent, user: user} do
      envs =
        for env <- ["dev", nil], into: %{} do
          sandbox =
            insert(:project,
              parent: parent,
              env: env,
              project_users: [%{user_id: user.id, role: :editor}]
            )

          {sandbox.id, env}
        end

      for {id, env} <- envs do
        assert conn
               |> get(~p"/api/projects/#{id}")
               |> json_response(200)
               |> get_in(["data", "attributes", "env"]) == env
      end
    end
  end

  describe "showing, with a service account that has projects:write" do
    setup %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])
      %{conn: conn}
    end

    test "shows a project it is not a member of", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project,
          env: "production",
          retention_policy: :retain_with_errors,
          project_users: [%{user: owner, role: :owner}]
        )

      conn = get(conn, ~p"/api/projects/#{project.id}")

      assert %{"id" => id, "attributes" => attributes} =
               json_response(conn, 200)["data"]

      assert id == project.id

      assert attributes == %{
               "name" => project.name,
               "description" => project.description,
               "env" => "production",
               "requires_mfa" => false,
               "retention_policy" => "retain_with_errors",
               "inserted_at" => DateTime.to_iso8601(project.inserted_at),
               "updated_at" => DateTime.to_iso8601(project.updated_at)
             }
    end
  end

  describe "showing, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "shows the project with every attribute set", %{conn: conn, user: user} do
      project =
        insert(:project,
          description: "Patient intake to DHIS2",
          env: "production",
          retention_policy: :retain_with_errors,
          project_users: [%{user: user, role: :owner}]
        )

      url = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"

      response =
        conn
        |> get(~p"/api/projects/#{project.id}")
        |> assert_spec_response(200)

      assert response == %{
               "data" => %{
                 "type" => "projects",
                 "id" => project.id,
                 "attributes" => %{
                   "name" => project.name,
                   "description" => "Patient intake to DHIS2",
                   "env" => "production",
                   "requires_mfa" => false,
                   "retention_policy" => "retain_with_errors",
                   "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                   "updated_at" => DateTime.to_iso8601(project.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{"self" => url}
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end
  end
end
