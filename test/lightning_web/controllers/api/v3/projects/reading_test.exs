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
                         %{"type" => "project-membership", "id" => membership.id}
                       ]
                     }
                   },
                   "links" => %{"self" => "#{url}/api/v3/projects/#{project.id}"}
                 }
               ],
               "included" => [
                 %{
                   "type" => "project-membership",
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
