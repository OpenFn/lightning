defmodule LightningWeb.API.V3.Projects.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "listing" do
    test "answers as /api/projects does, includes and all, with every link under /api/v3",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "alpha",
          project_users: [%{user: user, role: :owner}]
        )

      [membership] = project.project_users
      url = LightningWeb.Endpoint.url()
      page_url = "#{url}/api/v3/projects?include=members&page=1&page_size=10"

      response =
        conn
        |> get(~p"/api/v3/projects?include=members")
        |> json_response(200)

      assert response == %{
               "data" => [
                 %{
                   "type" => "projects",
                   "id" => project.id,
                   "attributes" => %{
                     "name" => "alpha",
                     "description" => nil,
                     "env" => "main",
                     "requires_mfa" => false,
                     "retention_policy" => "retain_all",
                     "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                     "updated_at" => DateTime.to_iso8601(project.updated_at)
                   },
                   "relationships" => %{
                     "members" => %{
                       "data" => [
                         %{
                           "type" => "project-memberships",
                           "id" => membership.id
                         }
                       ]
                     }
                   },
                   "links" => %{"self" => "#{url}/api/v3/projects/#{project.id}"}
                 }
               ],
               "included" => [
                 %{
                   "type" => "project-memberships",
                   "id" => membership.id,
                   "attributes" => %{"role" => "owner"},
                   "relationships" => %{
                     "project" => %{
                       "data" => %{"type" => "projects", "id" => project.id}
                     },
                     "user" => %{"data" => %{"type" => "users", "id" => user.id}}
                   }
                 },
                 %{
                   "type" => "users",
                   "id" => user.id,
                   "attributes" => %{
                     "first_name" => user.first_name,
                     "last_name" => user.last_name,
                     "email" => user.email
                   }
                 }
               ],
               "meta" => %{
                 "total_entries" => 1,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => %{
                 "self" => page_url,
                 "first" => page_url,
                 "last" => page_url,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end
  end

  describe "listing with include=workflows" do
    test "includes each workflow whole, as the v3 workflow list gives it, with only its project",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])

      workflow =
        insert(:simple_workflow,
          project: project,
          name: "Nightly payments",
          concurrency: 2,
          state: :live,
          positions: %{"node" => %{"x" => 1, "y" => 2}}
        )

      response =
        conn
        |> get(~p"/api/v3/projects?include=workflows")
        |> json_response(200)

      assert response["included"] == [
               %{
                 "type" => "workflows",
                 "id" => workflow.id,
                 "attributes" => %{
                   "name" => "Nightly payments",
                   "lock_version" => workflow.lock_version,
                   "concurrency" => 2,
                   "enable_job_logs" => workflow.enable_job_logs,
                   "positions" => %{"node" => %{"x" => 1, "y" => 2}},
                   "state" => "live",
                   "inserted_at" => DateTime.to_iso8601(workflow.inserted_at),
                   "updated_at" => DateTime.to_iso8601(workflow.updated_at)
                 },
                 "relationships" => %{
                   "project" => %{
                     "data" => %{"type" => "projects", "id" => project.id}
                   }
                 }
               }
             ]

      assert response["included"] ==
               conn
               |> get(~p"/api/v3/projects/#{project}/workflows")
               |> json_response(200)
               |> Map.fetch!("data")
    end

    test "costs the same number of queries for one project as for several",
         %{conn: conn, user: user} do
      list = fn ->
        conn
        |> get(~p"/api/v3/projects?include=workflows,members")
        |> json_response(200)
      end

      add_project = fn ->
        project = insert(:project, project_users: [%{user: user}])
        insert_list(2, :simple_workflow, project: project)
      end

      add_project.()
      {_response, one_project} = Lightning.QueryCountHelpers.count_queries(list)

      for _ <- 1..3, do: add_project.()

      assert {%{"data" => [_, _, _, _]}, ^one_project} =
               Lightning.QueryCountHelpers.count_queries(list)
    end
  end

  describe "listing, for support staff" do
    test "lists their own projects and every live, top-level one that allows support access, once each, by name, with includes",
         %{conn: conn} do
      support = insert(:user, support_user: true)
      other = insert(:user)

      own =
        insert(:project,
          name: "alpha",
          allow_support_access: true,
          project_users: [%{user: support, role: :viewer}]
        )

      supported =
        insert(:project,
          name: "bravo",
          allow_support_access: true,
          project_users: [%{user: other, role: :owner}]
        )

      insert(:project, name: "charlie", project_users: [%{user: other}])

      insert(:project,
        name: "delta",
        allow_support_access: true,
        scheduled_deletion: DateTime.utc_now()
      )

      insert(:project,
        name: "echo",
        allow_support_access: true,
        parent: supported
      )

      [membership] = supported.project_users

      %{"data" => data} =
        conn
        |> assign_bearer(support)
        |> get(~p"/api/v3/projects?include=members")
        |> json_response(200)

      assert Enum.map(data, & &1["id"]) == [own.id, supported.id]

      assert List.last(data)["relationships"] == %{
               "members" => %{
                 "data" => [
                   %{"type" => "project-memberships", "id" => membership.id}
                 ]
               }
             }
    end

    test "a person who isn't support staff doesn't see a project that allows support access",
         %{conn: conn} do
      insert(:project, allow_support_access: true)

      assert %{"data" => []} =
               conn |> get(~p"/api/v3/projects") |> json_response(200)
    end
  end

  describe "reading one" do
    test "answers with the project and its members, linked under /api/v3 without the request's query",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "alpha",
          description: "First",
          project_users: [%{user: user, role: :admin}]
        )

      self_link = "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}"

      response =
        conn
        |> get(~p"/api/v3/projects/#{project}?foo=bar")
        |> json_response(200)

      assert response == %{
               "data" => %{
                 "type" => "projects",
                 "id" => project.id,
                 "relationships" => %{},
                 "links" => %{"self" => self_link},
                 "attributes" => %{
                   "name" => "alpha",
                   "description" => "First",
                   "env" => "main",
                   "requires_mfa" => false,
                   "retention_policy" => "retain_all",
                   "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                   "updated_at" => DateTime.to_iso8601(project.updated_at),
                   "members" => [%{"email" => user.email, "role" => "admin"}]
                 }
               },
               "included" => [],
               "links" => %{"self" => self_link}
             }
    end
  end
end
