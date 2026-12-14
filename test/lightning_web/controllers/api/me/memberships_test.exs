defmodule LightningWeb.API.Me.MembershipsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Policies.ProjectUsers
  alias Lightning.Scope
  alias LightningWeb.API.MeJSON

  @roles [:owner, :admin, :editor, :viewer]

  # Every request here is for the 2027-03-31 version.
  setup %{conn: conn},
    do: %{conn: put_req_header(conn, "lightning-api-version", "2027-03-31")}

  setup %{conn: conn} do
    user = insert(:user)
    %{conn: session_conn(conn, user), user: user}
  end

  defp memberships(conn, query \\ %{}),
    do: conn |> get(~p"/api/me/memberships?#{query}") |> json_response(200)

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
                       "can_edit_workflows" => true,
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
        conn |> get(~p"/api/projects?include=members") |> json_response(200)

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
              |> json_response(200)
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
               "can_edit_workflows" => true,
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
               "can_edit_workflows" => false,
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
              |> json_response(200)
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
               |> put_req_header("lightning-api-version", "2027-03-31")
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

    test "are listed in the OpenAPI, each a required boolean" do
      %{"components" => %{"schemas" => %{"Abilities" => schema}}} =
        YamlElixir.read_from_file!("openapi/lightning.yaml")

      names =
        MeJSON.abilities()
        |> Keyword.keys()
        |> Enum.map(&Atom.to_string/1)
        |> Enum.sort()

      assert Enum.sort(schema["required"]) == names
      assert schema["properties"] |> Map.keys() |> Enum.sort() == names

      assert schema["properties"] |> Map.values() |> Enum.uniq() == [
               %{"type" => "boolean"}
             ]
    end
  end
end
