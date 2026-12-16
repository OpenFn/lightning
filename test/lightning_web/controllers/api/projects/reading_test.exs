defmodule LightningWeb.API.Projects.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.SpecHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "listing" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "page links carry the page size applied and no other query parameter",
         %{conn: conn, project: project} do
      insert(:workflow, project: project)

      page =
        conn
        |> get(~p"/api/projects?page=1&page_size=500&foo=bar")
        |> json_response(200)

      first =
        "#{LightningWeb.Endpoint.url()}/api/projects?page=1&page_size=100"

      assert page == %{
               "data" => [
                 %{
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
                   "links" => %{
                     "self" =>
                       "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"
                   },
                   "relationships" => %{},
                   "type" => "projects"
                 }
               ],
               "included" => [],
               "meta" => %{
                 "total_entries" => 1,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 100
               },
               "links" => %{
                 "first" => first,
                 "self" => first,
                 "last" => first,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "ignores an include it doesn't know, as v2.20.1 did, and reads the rest",
         %{conn: conn, project: project} do
      workflow = insert(:workflow, project: project)

      page =
        conn
        |> get(~p"/api/projects?include=workflows,bogus")
        |> json_response(200)

      assert [%{"id" => id, "relationships" => relationships}] = page["data"]
      assert id == project.id

      assert relationships == %{
               "workflows" => %{
                 "data" => [%{"type" => "workflows", "id" => workflow.id}]
               }
             }

      assert [%{"type" => "workflows", "id" => included}] = page["included"]
      assert included == workflow.id
      assert page["links"]["self"] =~ "include=workflows"
      refute page["links"]["self"] =~ "bogus"
    end

    test "lists only the projects the token's user belongs to", %{conn: conn} do
      other_user = insert(:user)

      other_project =
        insert(:project, project_users: [%{user_id: other_user.id}])

      ids =
        conn
        |> assign_bearer(other_user)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [other_project.id]
    end

    test "lists only the projects a superuser belongs to", %{
      conn: conn,
      project: project
    } do
      superuser = insert(:user, role: :superuser)

      member_project =
        insert(:project, project_users: [%{user_id: superuser.id}])

      ids =
        conn
        |> assign_bearer(superuser)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [member_project.id]
      refute project.id in ids
    end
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
        |> json_response(200)
        |> assert_matches_spec("ProjectDocument")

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

  describe "listing, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "answers with the include asked for, and every link under /api/projects",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "alpha",
          project_users: [%{user: user, role: :owner}]
        )

      [membership] = project.project_users
      url = LightningWeb.Endpoint.url()
      page_url = "#{url}/api/projects?include=members&page=1&page_size=10"

      response =
        conn
        |> get(~p"/api/projects?include=members")
        |> json_response(200)
        |> assert_matches_spec("ProjectList")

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
                   "links" => %{"self" => "#{url}/api/projects/#{project.id}"}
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

  describe "listing with include=workflows, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "includes each workflow whole, as the paged workflow list gives it, with only its project",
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
        |> get(~p"/api/projects?include=workflows")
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
               |> get(~p"/api/projects/#{project}/workflows")
               |> json_response(200)
               |> Map.fetch!("data")
    end
  end

  describe "listing, for support staff, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "lists their own projects and every live, top-level one that allows support access, once each, by name, with includes and stats",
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

      %{"data" => data, "included" => included} =
        conn
        |> assign_bearer(support)
        |> get(~p"/api/projects?include=members,stats")
        |> json_response(200)

      assert Enum.map(data, & &1["id"]) == [own.id, supported.id]

      assert List.last(data)["relationships"] == %{
               "members" => %{
                 "data" => [
                   %{"type" => "project-memberships", "id" => membership.id}
                 ]
               },
               "stats" => %{
                 "data" => %{"type" => "project-stats", "id" => supported.id}
               }
             }

      # Support access isn't a membership, so it isn't counted.
      assert %{"attributes" => %{"collaborators_count" => 1}} =
               Enum.find(
                 included,
                 &(&1["type"] == "project-stats" and &1["id"] == supported.id)
               )
    end

    test "a person who isn't support staff doesn't see a project that allows support access",
         %{conn: conn} do
      insert(:project, allow_support_access: true)

      assert %{"data" => []} =
               conn |> get(~p"/api/projects") |> json_response(200)
    end
  end
end
