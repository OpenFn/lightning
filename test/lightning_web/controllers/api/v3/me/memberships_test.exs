defmodule LightningWeb.API.V3.Me.MembershipsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Policies.ProjectUsers
  alias Lightning.Scope

  @roles [:owner, :admin, :editor, :viewer]

  setup %{conn: conn} do
    user = insert(:user)
    %{conn: session_conn(conn, user), user: user}
  end

  defp memberships(conn, query \\ %{}),
    do: conn |> get(~p"/api/v3/me/memberships?#{query}") |> json_response(200)

  describe "listing" do
    test "answers the caller's membership with its role, abilities, project and user",
         %{conn: conn, user: user} do
      project =
        insert(:project, project_users: [%{user: user, role: :owner}])

      [membership] = project.project_users

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/me/memberships?page=1&page_size=10"

      assert memberships(conn) == %{
               "data" => [
                 %{
                   "type" => "project-membership",
                   "id" => membership.id,
                   "attributes" => %{
                     "role" => "owner",
                     "abilities" => %{
                       "access_project" => true,
                       "add_project_user" => true,
                       "create_channel" => true,
                       "create_project_credential" => true,
                       "create_workflow" => true,
                       "delete_channel" => true,
                       "delete_project" => true,
                       "delete_workflow" => true,
                       "edit_data_retention" => true,
                       "edit_digest_alerts" => true,
                       "edit_failure_alerts" => true,
                       "edit_project" => true,
                       "edit_run_settings" => true,
                       "edit_workflow" => true,
                       "initiate_github_sync" => true,
                       "list_project_credentials" => true,
                       "publish_template" => false,
                       "remove_project_user" => true,
                       "run_workflow" => true,
                       "update_channel" => true,
                       "write_github_connection" => true,
                       "write_webhook_auth_method" => true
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
               "#{LightningWeb.Endpoint.url()}/api/v3/me/memberships?page=2&page_size=2"
    end

    test "gives the same id for a membership as include=members on the projects list",
         %{conn: conn, user: user} do
      insert(:project, project_users: [%{user: user, role: :editor}])

      [%{"id" => id}] = memberships(conn)["data"]

      %{"included" => included} =
        conn |> get(~p"/api/v3/projects?include=members") |> json_response(200)

      assert [^id] =
               for(
                 %{"type" => "project-membership", "id" => id} <- included,
                 do: id
               )
    end

    test "lists memberships in exactly the projects /api/v3/projects lists", %{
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
              |> get(~p"/api/v3/projects")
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
          Map.new(
            ProjectUsers.actions(),
            &{Atom.to_string(&1), ProjectUsers.permitted?(&1, scope)}
          )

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
               Map.new(ProjectUsers.actions(), &{Atom.to_string(&1), false})
    end

    test "are listed in the OpenAPI, each a required boolean, exactly as the policy names its actions" do
      %{"components" => %{"schemas" => %{"Abilities" => schema}}} =
        YamlElixir.read_from_file!("openapi/lightning.yaml")

      names =
        ProjectUsers.actions() |> Enum.map(&Atom.to_string/1) |> Enum.sort()

      assert Enum.sort(schema["required"]) == names
      assert schema["properties"] |> Map.keys() |> Enum.sort() == names

      assert schema["properties"] |> Map.values() |> Enum.uniq() == [
               %{"type" => "boolean"}
             ]
    end
  end
end
