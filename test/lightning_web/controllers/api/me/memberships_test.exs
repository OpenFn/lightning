defmodule LightningWeb.API.Me.MembershipsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  alias Lightning.Policies.ProjectUsers
  alias Lightning.Scope
  alias LightningWeb.API.MeJSON

  @roles [:owner, :admin, :editor, :viewer]

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    user = insert(:user)
    %{conn: session_conn(conn, user), user: user}
  end

  defp memberships(conn, query \\ %{}),
    do:
      conn |> get(~p"/api/me/memberships?#{query}") |> assert_spec_response(200)

  describe "listing" do
    test "answers the caller's membership with its role, abilities, project and user",
         %{conn: conn, user: user} do
      project =
        insert(:project, project_users: [%{user: user, role: :owner}])

      [membership] = project.project_users

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/me/memberships?page=1&page_size=10"

      assert memberships(conn) == %{
               "data" => [
                 %{
                   "type" => "project-memberships",
                   "id" => membership.id,
                   "attributes" => %{
                     "role" => "owner",
                     "abilities" => %{
                       "can_edit_project" => true,
                       "can_edit_data_retention" => true,
                       "can_edit_workflows" => true,
                       "can_create_workflows" => true,
                       "can_delete_workflows" => true,
                       "can_run" => true,
                       "can_manage_members" => true
                     }
                   },
                   "relationships" => %{
                     "project" => %{
                       "data" => %{"type" => "projects", "id" => project.id}
                     },
                     "user" => %{"data" => %{"type" => "users", "id" => user.id}}
                   }
                 }
               ],
               "included" => [],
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

    test "lists only the caller's own rows, never another member's", %{
      conn: conn,
      user: user
    } do
      other = insert(:user)

      shared =
        insert(:project,
          project_users: [
            %{user: user, role: :viewer},
            %{user: other, role: :owner}
          ]
        )

      insert(:project, project_users: [%{user: other, role: :owner}])

      [own] = Enum.filter(shared.project_users, &(&1.user_id == user.id))

      assert %{"data" => [%{"id" => id, "relationships" => relationships}]} =
               memberships(conn)

      assert id == own.id
      assert relationships["user"]["data"]["id"] == user.id
    end

    test "pages by project name, the links carrying the page size", %{
      conn: conn,
      user: user
    } do
      [a, b, c] =
        for name <- ["alpha", "bravo", "charlie"] do
          project =
            insert(:project,
              name: name,
              project_users: [%{user: user, role: :viewer}]
            )

          hd(project.project_users).id
        end

      first = memberships(conn, %{page_size: 2})
      second = memberships(conn, %{page: 2, page_size: 2})

      assert Enum.map(first["data"], & &1["id"]) == [a, b]
      assert Enum.map(second["data"], & &1["id"]) == [c]
      assert first["meta"]["total_entries"] == 3

      assert first["links"]["next"] ==
               "#{LightningWeb.Endpoint.url()}/api/me/memberships?page=2&page_size=2"
    end

    test "gives the same id for a membership as include=members on the projects list",
         %{conn: conn, user: user} do
      insert(:project, project_users: [%{user: user, role: :editor}])

      [%{"id" => id}] = memberships(conn)["data"]

      %{"included" => included} =
        conn
        |> get(~p"/api/projects?include=members")
        |> assert_spec_response(200)

      assert [^id] =
               for(
                 %{"type" => "project-memberships", "id" => id} <- included,
                 do: id
               )
    end

    test "lists memberships in exactly the projects /api/projects lists", %{
      conn: conn,
      user: user
    } do
      live = insert(:project, project_users: [%{user: user, role: :owner}])

      insert(:project,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: user, role: :owner}]
      )

      insert(:project,
        parent: live,
        project_users: [%{user: user, role: :owner}]
      )

      project_ids =
        for %{"id" => id} <-
              conn
              |> get(~p"/api/projects")
              |> assert_spec_response(200)
              |> Map.fetch!("data"),
            do: id

      membership_project_ids =
        for %{"relationships" => %{"project" => %{"data" => %{"id" => id}}}} <-
              memberships(conn)["data"],
            do: id

      assert project_ids == [live.id]
      assert membership_project_ids == project_ids
    end
  end

  describe "filtering by project" do
    defp by_project(conn, project_id),
      do: memberships(conn, %{filter: %{project: project_id}})

    test "answers the one membership the whole list gives for that project, the page links keeping the filter",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "bravo",
          project_users: [%{user: user, role: :editor}]
        )

      for name <- ["alpha", "charlie"],
          do:
            insert(:project,
              name: name,
              project_users: [%{user: user, role: :owner}]
            )

      [whole] =
        for %{"relationships" => %{"project" => %{"data" => %{"id" => id}}}} =
              membership <- memberships(conn)["data"],
            id == project.id,
            do: membership

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/me/memberships?" <>
          "filter[project]=#{project.id}&page=1&page_size=10"

      assert by_project(conn, project.id) == %{
               "data" => [whole],
               "included" => [],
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

    test "answers what the whole list has for the project: the membership with every ability false where MFA is unmet, nothing where it has none",
         %{conn: conn, user: user} do
      mfa = insert(:project, requires_mfa: true, project_users: [%{user: user}])

      scheduled =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: user}]
        )

      sandbox = insert(:project, parent: mfa, project_users: [%{user: user}])
      not_member = insert(:project, project_users: [%{user: insert(:user)}])

      whole =
        Map.new(memberships(conn)["data"], fn membership ->
          {membership["relationships"]["project"]["data"]["id"], membership}
        end)

      assert Map.keys(whole) == [mfa.id]

      for {name, project_id} <- [
            mfa: mfa.id,
            scheduled_for_deletion: scheduled.id,
            sandbox: sandbox.id,
            not_a_member: not_member.id,
            no_such_project: Ecto.UUID.generate()
          ] do
        assert by_project(conn, project_id)["data"] ==
                 List.wrap(whole[project_id]),
               "#{name}"
      end
    end

    test "answers support staff the support membership of a project they reach by support access alone",
         %{conn: conn} do
      support = insert(:user, support_user: true)
      conn = session_conn(conn, support)
      project = insert(:project, allow_support_access: true)
      insert(:project, allow_support_access: true)

      assert %{"data" => [membership]} = by_project(conn, project.id)
      assert membership["id"] == project.id
      assert membership["attributes"]["role"] == "support"
    end

    test "refuses a project id that isn't a UUID, and any other filter", %{
      conn: conn
    } do
      not_uuid = [
        %{
          "parameter" => "filter[project]",
          "code" => "type",
          "detail" => "is not a UUID"
        }
      ]

      other = [
        %{
          "parameter" => "filter",
          "code" => "not_allowed",
          "detail" => "can filter by project only, as filter[project]"
        }
      ]

      for {query, entries} <- [
            {"filter[project]=not-a-uuid", not_uuid},
            {"filter[project]=", not_uuid},
            {"filter[project]=aaaaaaaaaaaaaaaa", not_uuid},
            {"filter[project][]=#{Ecto.UUID.generate()}", not_uuid},
            {"filter[projects]=#{Ecto.UUID.generate()}", other},
            {"filter[project]=#{Ecto.UUID.generate()}&filter[role]=owner",
             other},
            {"filter=#{Ecto.UUID.generate()}", other}
          ] do
        conn = get(conn, "/api/me/memberships?" <> query)

        assert_problem(conn, 400, :invalid_parameter, entries)
        assert_spec_response(conn, 400)
      end
    end

    test "costs the same queries filtered or not, whatever the number of projects",
         %{conn: conn, user: user} do
      add_project = fn ->
        insert(:project, project_users: [%{user: user, role: :editor}])
      end

      project = add_project.()
      {_response, whole} = count_queries(fn -> memberships(conn) end)

      for _ <- 1..3, do: add_project.()

      assert {%{"data" => [_, _, _, _]}, ^whole} =
               count_queries(fn -> memberships(conn) end)

      assert {%{"data" => [_]}, ^whole} =
               count_queries(fn -> by_project(conn, project.id) end)
    end
  end

  describe "listing, for support staff" do
    setup %{conn: conn} do
      support = insert(:user, support_user: true)
      %{conn: session_conn(conn, support), support: support}
    end

    test "answers a project reached by support access alone as a support membership with the project's id",
         %{conn: conn, support: support} do
      project =
        insert(:project,
          allow_support_access: true,
          project_users: [%{user: insert(:user), role: :owner}]
        )

      {:ok, scope} = Scope.fetch(support, project)

      assert %{"data" => [membership]} = memberships(conn)

      assert membership == %{
               "type" => "project-memberships",
               "id" => project.id,
               "attributes" => %{
                 "role" => "support",
                 "abilities" =>
                   Map.new(MeJSON.abilities(), fn {name, action} ->
                     {Atom.to_string(name),
                      ProjectUsers.permitted?(action, scope)}
                   end)
               },
               "relationships" => %{
                 "project" => %{
                   "data" => %{"type" => "projects", "id" => project.id}
                 },
                 "user" => %{"data" => %{"type" => "users", "id" => support.id}}
               }
             }

      assert membership["attributes"]["abilities"] == %{
               "can_edit_project" => false,
               "can_edit_data_retention" => false,
               "can_edit_workflows" => true,
               "can_create_workflows" => true,
               "can_delete_workflows" => true,
               "can_run" => true,
               "can_manage_members" => false
             }
    end

    test "a membership row wins over support access", %{
      conn: conn,
      support: support
    } do
      project =
        insert(:project,
          allow_support_access: true,
          project_users: [%{user: support, role: :viewer}]
        )

      [row] = project.project_users

      assert %{"data" => [membership]} = memberships(conn)
      assert membership["id"] == row.id
      assert membership["attributes"]["role"] == "viewer"

      assert membership["attributes"]["abilities"] == %{
               "can_edit_project" => false,
               "can_edit_data_retention" => false,
               "can_edit_workflows" => false,
               "can_create_workflows" => false,
               "can_delete_workflows" => false,
               "can_run" => false,
               "can_manage_members" => false
             }
    end

    test "lists memberships in exactly the projects /api/projects lists them in",
         %{conn: conn, support: support} do
      live = insert(:project, name: "c", allow_support_access: true)
      insert(:project, name: "a", project_users: [%{user: support}])
      insert(:project, name: "b")

      insert(:project,
        allow_support_access: true,
        scheduled_deletion: DateTime.utc_now()
      )

      insert(:project, allow_support_access: true, parent: live)

      project_ids =
        for %{"id" => id} <-
              conn
              |> get(~p"/api/projects")
              |> assert_spec_response(200)
              |> Map.fetch!("data"),
            do: id

      membership_project_ids =
        for %{"relationships" => %{"project" => %{"data" => %{"id" => id}}}} <-
              memberships(conn)["data"],
            do: id

      assert length(project_ids) == 2
      assert membership_project_ids == project_ids
    end

    test "a person who isn't support staff gets nothing from support access",
         %{user: user} do
      insert(:project, allow_support_access: true)

      assert %{"data" => []} =
               build_conn()
               |> put_req_header("lightning-api-version", "2026-12-01")
               |> session_conn(user)
               |> memberships()
    end
  end

  describe "abilities" do
    test "each equals the policy's answer for its action, for every role", %{
      conn: conn,
      user: user
    } do
      projects =
        for role <- @roles,
            do:
              insert(:project,
                name: "#{role}",
                project_users: [%{user: user, role: role}]
              )

      by_project =
        Map.new(memberships(conn)["data"], fn membership ->
          {membership["relationships"]["project"]["data"]["id"],
           membership["attributes"]["abilities"]}
        end)

      for project <- projects do
        {:ok, scope} = Scope.fetch(user, project)

        expected =
          Map.new(MeJSON.abilities(), fn {name, action} ->
            {Atom.to_string(name), ProjectUsers.permitted?(action, scope)}
          end)

        assert by_project[project.id] == expected,
               "#{scope.role}: #{inspect(by_project[project.id])}, policy says #{inspect(expected)}"
      end

      # So the table can't pass by every answer being the same.
      assert by_project |> Map.values() |> Enum.uniq() |> length() > 1
    end

    test "let owners, admins and editors create and delete workflows, and not viewers, and only owners and admins change data retention",
         %{conn: conn, user: user} do
      for role <- @roles,
          do:
            insert(:project,
              name: "#{role}",
              project_users: [%{user: user, role: role}]
            )

      by_role =
        Map.new(memberships(conn)["data"], fn %{"attributes" => attributes} ->
          {attributes["role"],
           Map.take(attributes["abilities"], [
             "can_create_workflows",
             "can_delete_workflows",
             "can_edit_data_retention"
           ])}
        end)

      assert by_role ==
               Map.new(
                 [
                   owner: {true, true},
                   admin: {true, true},
                   editor: {true, false},
                   viewer: {false, false}
                 ],
                 fn {role, {workflows, retention}} ->
                   {Atom.to_string(role),
                    %{
                      "can_create_workflows" => workflows,
                      "can_delete_workflows" => workflows,
                      "can_edit_data_retention" => retention
                    }}
                 end
               )
    end

    test "are all false in a project whose MFA the caller hasn't set up, which is still listed",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :owner}]
        )

      assert [membership] = memberships(conn)["data"]
      assert membership["relationships"]["project"]["data"]["id"] == project.id
      assert membership["attributes"]["role"] == "owner"

      assert membership["attributes"]["abilities"] ==
               Map.new(MeJSON.abilities(), fn {name, _action} ->
                 {Atom.to_string(name), false}
               end)
    end

    test "are each answered by an action the project policy decides, so renaming one fails here" do
      assert Keyword.values(MeJSON.abilities()) -- ProjectUsers.actions() == []
    end
  end
end
