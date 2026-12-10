defmodule LightningWeb.API.ProjectMembers.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "listing a project's members" do
    test "a viewer sees every member with their role, sorted by first name",
         %{conn: conn} do
      viewer = insert(:user, first_name: "Zed")
      owner = insert(:user, first_name: "Ada")
      editor = insert(:user, first_name: "Grace")

      project =
        insert(:project,
          project_users: [
            %{user: viewer, role: :viewer},
            %{user: owner, role: :owner},
            %{user: editor, role: :editor, failure_alert: true, digest: :weekly}
          ]
        )

      body =
        conn
        |> assign_bearer(viewer)
        |> get(~p"/api/projects/#{project}/members")
        |> json_response(200)

      members =
        project.id
        |> Lightning.Projects.get_project_users!()
        |> Enum.sort_by(& &1.user.first_name)

      first =
        "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members?page=1&page_size=10"

      assert body == %{
               "data" => Enum.map(members, &member_resource(project.id, &1)),
               "included" => [],
               "links" => %{
                 "self" => first,
                 "first" => first,
                 "last" => first,
                 "next" => nil,
                 "prev" => nil
               }
             }

      assert Enum.map(body["data"], & &1["attributes"]["role"]) ==
               ~w(owner editor viewer)
    end

    test "is paged", %{conn: conn} do
      owner = insert(:user, first_name: "A")

      project =
        insert(:project,
          project_users:
            [%{user: owner, role: :owner}] ++
              for(
                n <- 1..3,
                do: %{user: insert(:user, first_name: "B#{n}"), role: :viewer}
              )
        )

      body =
        conn
        |> assign_bearer(owner)
        |> get(~p"/api/projects/#{project}/members?page=2&page_size=2")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["attributes"]["first_name"]) ==
               ~w(B2 B3)

      base = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members"

      assert body["links"] == %{
               "self" => "#{base}?page=2&page_size=2",
               "first" => "#{base}?page=1&page_size=2",
               "last" => "#{base}?page=2&page_size=2",
               "next" => nil,
               "prev" => "#{base}?page=1&page_size=2"
             }
    end

    test "the service account with projects:write may list", %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      {conn, _account} = with_service_account(conn, ["projects:write"])

      body =
        conn |> get(~p"/api/projects/#{project}/members") |> json_response(200)

      assert [%{"id" => id}] = body["data"]
      assert id == owner.id
    end

    test "a superuser who isn't a member is refused", %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      superuser = insert(:user, role: :superuser)

      conn
      |> assign_bearer(superuser)
      |> get(~p"/api/projects/#{project}/members")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
