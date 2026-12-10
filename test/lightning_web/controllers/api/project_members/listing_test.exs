defmodule LightningWeb.API.ProjectMembers.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.ApiMembersHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "listing" do
    test "a viewer sees every member and their role, sorted by first name",
         %{conn: conn} do
      owner = insert(:user, first_name: "Ada")
      viewer = insert(:user, first_name: "Zed")
      editor = insert(:user, first_name: "Grace")

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: viewer, role: :viewer},
            %{user: editor, role: :editor, failure_alert: true, digest: :weekly}
          ]
        )

      rows =
        Lightning.Projects.get_project_users!(project.id)
        |> Map.new(&{&1.user_id, &1})

      first =
        "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members?page=1&page_size=10"

      body =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/projects/#{project.id}/members")
        |> json_response(200)

      assert body == %{
               "data" => [
                 member_resource(rows[owner.id], owner),
                 member_resource(rows[editor.id], editor),
                 member_resource(rows[viewer.id], viewer)
               ],
               "included" => [],
               "links" => %{
                 "self" => first,
                 "first" => first,
                 "last" => first,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "pages by page and page_size", %{conn: conn} do
      owner = insert(:user, first_name: "A")
      second = insert(:user, first_name: "B")

      project =
        insert(:project,
          project_users: [%{user: owner, role: :owner}, %{user: second}]
        )

      body =
        conn
        |> with_pat(owner)
        |> get(~p"/api/projects/#{project.id}/members?page=2&page_size=1")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [second.id]
      assert body["links"]["next"] == nil
      assert body["links"]["prev"] =~ "page=1&page_size=1"
    end

    test "the service account with projects:write lists members", %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      {conn, _account} = with_service_account(conn, ["projects:write"])

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/members")
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [owner.id]
    end
  end

  describe "who may reach it" do
    test "a stranger, a member short of MFA, a superuser who isn't a member, and a token without the grant are refused",
         %{conn: conn} do
      owner = insert(:user)
      stranger = insert(:user)
      short_of_mfa = insert(:user)
      superuser = insert(:user, role: :superuser)

      project = insert(:project, project_users: [%{user: owner, role: :owner}])

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :viewer}]
        )

      {no_grant, _account} = with_service_account(conn, ["credentials:write"])

      for {caller, project_id} <- [
            {with_pat(conn, stranger), project.id},
            {with_pat(conn, stranger), Ecto.UUID.generate()},
            {with_pat(conn, stranger), "not-a-uuid"},
            {with_pat(conn, short_of_mfa), mfa_project.id}
          ] do
        caller
        |> get("/api/projects/#{project_id}/members")
        |> assert_problem(403, :forbidden, [])
      end

      # A superuser may learn which projects exist, but isn't a member.
      conn
      |> with_pat(superuser)
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(403, :forbidden, [])

      no_grant
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(403, :insufficient_scope)
    end

    test "a project scheduled for deletion is 403 to a stranger and 409 to a member",
         %{conn: conn} do
      owner = insert(:user)
      project = scheduled_project([%{user: owner, role: :owner}])

      conn
      |> with_pat(insert(:user))
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(403, :forbidden, [])

      conn
      |> with_pat(owner)
      |> get(~p"/api/projects/#{project.id}/members")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "the service account hears 404 for an unknown project and 400 for a malformed id",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> get("/api/projects/#{Ecto.UUID.generate()}/members")
      |> assert_problem(404, :not_found, [])

      conn
      |> get("/api/projects/not-a-uuid/members")
      |> assert_problem(400, :invalid_parameter)
    end
  end
end
