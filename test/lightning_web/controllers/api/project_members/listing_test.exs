defmodule LightningWeb.API.ProjectMembers.ListingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "listing members" do
    test "a viewer sees every member with their role, sorted by first name",
         %{conn: conn} do
      viewer = insert(:user, first_name: "Zed", last_name: "Viewer")
      owner = insert(:user, first_name: "Ada", last_name: "Lovelace")

      project =
        insert(:project,
          project_users: [
            %{user: viewer, role: :viewer},
            %{user: owner, role: :owner, failure_alert: true, digest: :weekly}
          ]
        )

      body =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/members")
        |> json_response(200)

      base = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"

      assert body["data"] == [
               %{
                 "type" => "project_members",
                 "id" => owner.id,
                 "attributes" => %{
                   "email" => owner.email,
                   "first_name" => "Ada",
                   "last_name" => "Lovelace",
                   "role" => "owner",
                   "failure_alert" => true,
                   "digest" => "weekly"
                 },
                 "relationships" => %{},
                 "links" => %{"self" => "#{base}/members/#{owner.id}"}
               },
               %{
                 "type" => "project_members",
                 "id" => viewer.id,
                 "attributes" => %{
                   "email" => viewer.email,
                   "first_name" => "Zed",
                   "last_name" => "Viewer",
                   "role" => "viewer",
                   "failure_alert" => false,
                   "digest" => "never"
                 },
                 "relationships" => %{},
                 "links" => %{"self" => "#{base}/members/#{viewer.id}"}
               }
             ]

      assert body["included"] == []

      assert body["meta"] == %{
               "page_number" => 1,
               "page_size" => 10,
               "total_entries" => 2,
               "total_pages" => 1
             }
    end

    test "the list is paged", %{conn: conn} do
      viewer = insert(:user, first_name: "A")

      project =
        insert(:project,
          project_users:
            [%{user: viewer, role: :viewer}] ++
              for(
                n <- 1..3,
                do: %{user: build(:user, first_name: "B#{n}"), role: :editor}
              )
        )

      body =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/members?page=2&page_size=2")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["attributes"]["first_name"]) == [
               "B2",
               "B3"
             ]

      base = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members"

      assert body["links"] == %{
               "self" => "#{base}?page=2&page_size=2",
               "first" => "#{base}?page=1&page_size=2",
               "last" => "#{base}?page=2&page_size=2",
               "next" => nil,
               "prev" => "#{base}?page=1&page_size=2"
             }
    end

    test "the service account with projects:write may list members", %{
      conn: conn
    } do
      project =
        insert(:project, project_users: [%{user: build(:user), role: :owner}])

      {conn, _account} = with_service_account(conn, ["projects:write"])

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/members")
        |> json_response(200)

      assert [%{"attributes" => %{"role" => "owner"}}] = body["data"]
    end
  end

  describe "who may reach it" do
    test "a stranger, a superuser who isn't a member and a member short of MFA get the same 403 for an existing, unknown and malformed project",
         %{conn: conn} do
      [stranger, short_of_mfa] = insert_list(2, :user)
      superuser = insert(:user, role: :superuser)

      project =
        insert(:project, project_users: [%{user: build(:user), role: :owner}])

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :admin}]
        )

      for {user, ids} <- [
            {stranger, [project.id, Ecto.UUID.generate(), "not-a-uuid"]},
            {short_of_mfa, [mfa_project.id, Ecto.UUID.generate(), "not-a-uuid"]},
            {superuser, [project.id]}
          ],
          id <- ids do
        conn
        |> with_pat(user)
        |> get("/api/projects/#{id}/members")
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a superuser hears 404 for an unknown project and 400 for a malformed id",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)

      conn
      |> with_pat(superuser)
      |> get("/api/projects/#{Ecto.UUID.generate()}/members")
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(superuser)
      |> get("/api/projects/not-a-uuid/members")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "project_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "a member of a project scheduled for deletion gets 409", %{conn: conn} do
      viewer = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: viewer, role: :viewer}]
        )

      conn
      |> with_pat(viewer)
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a service account token without projects:write is refused", %{
      conn: conn
    } do
      project = insert(:project)
      {conn, _account} = with_service_account(conn, ["collections:write"])

      conn
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(403, :insufficient_scope, [])
    end
  end
end
