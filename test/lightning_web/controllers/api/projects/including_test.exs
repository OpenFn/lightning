defmodule LightningWeb.API.Projects.IncludingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "listing with include" do
    test "puts workflows and members on each project and each record once in included",
         %{conn: conn, user: user} do
      colleague = insert(:user, first_name: "Ada", last_name: "Lovelace")
      stranger = insert(:user)

      alpha =
        insert(:project,
          name: "alpha",
          project_users: [
            %{user: user, role: :owner},
            %{user: colleague, role: :editor}
          ]
        )

      beta =
        insert(:project,
          name: "beta",
          project_users: [
            %{user: user, role: :viewer},
            %{user: colleague, role: :admin}
          ]
        )

      insert(:project,
        name: "hidden",
        project_users: [%{user: stranger, role: :owner}]
      )

      workflow = insert(:workflow, project: alpha, name: "Stripe to ledger")

      insert(:workflow,
        project: alpha,
        name: "deleted",
        deleted_at: DateTime.utc_now(:second)
      )

      [first, second] = Enum.sort_by([user, colleague], & &1.email)
      roles = %{alpha.id => %{user.id => "owner", colleague.id => "editor"}}

      roles =
        Map.put(roles, beta.id, %{user.id => "viewer", colleague.id => "admin"})

      members = fn project ->
        for member <- [first, second],
            do: %{
              "type" => "users",
              "id" => member.id,
              "meta" => %{"role" => roles[project.id][member.id]}
            }
      end

      response =
        conn
        |> get(~p"/api/projects?include=workflows,members")
        |> json_response(200)

      url = LightningWeb.Endpoint.url()

      page_url =
        "#{url}/api/projects?include=workflows%2Cmembers&page=1&page_size=10"

      user_record = fn member ->
        %{
          "type" => "users",
          "id" => member.id,
          "attributes" => %{
            "first_name" => member.first_name,
            "last_name" => member.last_name,
            "email" => member.email
          }
        }
      end

      assert response == %{
               "data" =>
                 for(
                   {project, workflows} <- [
                     {alpha, [%{"type" => "workflows", "id" => workflow.id}]},
                     {beta, []}
                   ],
                   do: %{
                     "type" => "projects",
                     "id" => project.id,
                     "attributes" => %{
                       "name" => project.name,
                       "description" => nil,
                       "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                       "updated_at" => DateTime.to_iso8601(project.updated_at)
                     },
                     "relationships" => %{
                       "workflows" => %{"data" => workflows},
                       "members" => %{"data" => members.(project)}
                     },
                     "links" => %{"self" => "#{url}/api/projects/#{project.id}"}
                   }
                 ),
               "included" => [
                 %{
                   "type" => "workflows",
                   "id" => workflow.id,
                   "attributes" => %{"name" => "Stripe to ledger"}
                 },
                 user_record.(first),
                 user_record.(second)
               ],
               "meta" => %{
                 "total_entries" => 2,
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

    test "carries only the relationship asked for; one not asked for is absent",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      workflow = insert(:workflow, project: project)

      for {include, relationships, included} <- [
            {"workflows",
             %{
               "workflows" => %{
                 "data" => [%{"type" => "workflows", "id" => workflow.id}]
               }
             }, [{"workflows", workflow.id}]},
            {"members",
             %{
               "members" => %{
                 "data" => [
                   %{
                     "type" => "users",
                     "id" => user.id,
                     "meta" => %{"role" => "owner"}
                   }
                 ]
               }
             }, [{"users", user.id}]}
          ] do
        response =
          conn
          |> get(~p"/api/projects?include=#{include}")
          |> json_response(200)

        assert [%{"relationships" => ^relationships}] = response["data"],
               include

        assert Enum.map(response["included"], &{&1["type"], &1["id"]}) ==
                 included,
               include
      end
    end

    test "page links keep include", %{conn: conn, user: user} do
      for name <- ["a", "b"],
          do: insert(:project, name: name, project_users: [%{user: user}])

      links =
        conn
        |> get(~p"/api/projects?include=members&page_size=1")
        |> json_response(200)
        |> Map.fetch!("links")

      base = "#{LightningWeb.Endpoint.url()}/api/projects?include=members"

      assert links == %{
               "self" => "#{base}&page=1&page_size=1",
               "first" => "#{base}&page=1&page_size=1",
               "last" => "#{base}&page=2&page_size=1",
               "next" => "#{base}&page=2&page_size=1",
               "prev" => nil
             }
    end

    test "costs the same number of queries for one project as for several",
         %{conn: conn, user: user} do
      list = fn ->
        conn
        |> get(~p"/api/projects?include=workflows,members")
        |> json_response(200)
      end

      add_project = fn ->
        project =
          insert(:project,
            project_users: [%{user: user}, %{user: insert(:user)}]
          )

        insert_list(2, :workflow, project: project)
      end

      add_project.()
      {_response, one_project} = count_queries(list)

      for _ <- 1..3, do: add_project.()
      assert {%{"data" => [_, _, _, _]}, ^one_project} = count_queries(list)
    end

    test "refuses a list with any value that isn't workflows or members",
         %{conn: conn, user: user} do
      insert(:project, project_users: [%{user: user}])

      conn
      |> get(~p"/api/projects?include=workflows,secrets")
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "include",
          "code" => "invalid_include",
          "detail" => "can't include secrets; use workflows or members"
        }
      ])
    end
  end
end
