defmodule LightningWeb.API.Projects.IncludingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  @moduletag api_version: "2026-12-01"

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

      # Inserted out of name order, and listed by name.
      second_workflow =
        insert(:workflow, project: alpha, name: "Stripe to ledger")

      first_workflow =
        insert(:workflow, project: alpha, name: "Nightly payments")

      workflows = [first_workflow, second_workflow]

      insert(:workflow,
        project: alpha,
        name: "deleted",
        deleted_at: DateTime.utc_now(:second)
      )

      # Members are ordered by email within each project.
      memberships = fn project ->
        Enum.sort_by(project.project_users, & &1.user.email)
      end

      members = fn project ->
        for pu <- memberships.(project),
            do: %{"type" => "project-memberships", "id" => pu.id}
      end

      response =
        conn
        |> get(~p"/api/projects?include=workflows,members")
        |> assert_spec_response(200)

      url = LightningWeb.Endpoint.url()

      page_url =
        "#{url}/api/projects?include=workflows%2Cmembers&page=1&page_size=10"

      assert response == %{
               "data" =>
                 for(
                   {project, workflows} <- [
                     {alpha,
                      for(
                        w <- workflows,
                        do: %{"type" => "workflows", "id" => w.id}
                      )},
                     {beta, []}
                   ],
                   do: %{
                     "type" => "projects",
                     "id" => project.id,
                     "attributes" => %{
                       "name" => project.name,
                       "description" => nil,
                       "env" => "main",
                       "color" => nil,
                       "concurrency" => nil,
                       "history_retention_period" => nil,
                       "dataclip_retention_period" => nil,
                       "parent_id" => nil,
                       "scheduled_deletion" => nil,
                       "allow_support_access" => false,
                       "requires_mfa" => false,
                       "retention_policy" => "retain_all",
                       "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                       "updated_at" => DateTime.to_iso8601(project.updated_at)
                     },
                     "relationships" => %{
                       "workflows" => %{"data" => workflows},
                       "members" => %{"data" => members.(project)}
                     },
                     "links" => %{
                       "self" => "#{url}/api/projects/#{project.id}"
                     }
                   }
                 ),
               "included" =>
                 for(
                   w <- workflows,
                   do: %{
                     "type" => "workflows",
                     "id" => w.id,
                     "attributes" => %{
                       "name" => w.name,
                       "lock_version" => w.lock_version,
                       "concurrency" => w.concurrency,
                       "enable_job_logs" => w.enable_job_logs,
                       "positions" => w.positions,
                       "state" => to_string(w.state),
                       "inserted_at" => DateTime.to_iso8601(w.inserted_at),
                       "updated_at" => DateTime.to_iso8601(w.updated_at)
                     },
                     "relationships" => %{
                       "project" => %{
                         "data" => %{"type" => "projects", "id" => alpha.id}
                       }
                     }
                   }
                 ) ++
                   Enum.map(memberships.(alpha), &membership_record/1) ++
                   Enum.map(memberships.(alpha), &user_record(&1.user)) ++
                   Enum.map(memberships.(beta), &membership_record/1),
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
      [pu] = project.project_users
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
                 "data" => [%{"type" => "project-memberships", "id" => pu.id}]
               }
             }, [{"project-memberships", pu.id}, {"users", user.id}]},
            {"stats",
             %{
               "stats" => %{
                 "data" => %{"type" => "project-stats", "id" => project.id}
               }
             }, [{"project-stats", project.id}]}
          ] do
        response =
          conn
          |> get(~p"/api/projects?include=#{include}")
          |> assert_spec_response(200)

        assert [%{"relationships" => ^relationships}] = response["data"],
               include

        assert Enum.map(response["included"], &{&1["type"], &1["id"]}) ==
                 included,
               include
      end
    end

    test "members are membership records with their role, project and user, and each user only by name and email",
         %{conn: conn, user: user} do
      superuser =
        insert(:user, role: :superuser, first_name: "Ada", last_name: "Byron")

      project =
        insert(:project,
          project_users: [
            %{user: user, role: :owner},
            %{user: superuser, role: :viewer}
          ]
        )

      memberships = Enum.sort_by(project.project_users, & &1.user.email)

      response =
        conn
        |> get(~p"/api/projects?include=members")
        |> assert_spec_response(200)

      assert response["included"] ==
               Enum.map(memberships, &membership_record/1) ++
                 Enum.map(memberships, &user_record(&1.user))
    end

    test "a user on two projects has a membership in each and one user record",
         %{conn: conn, user: user} do
      projects =
        for {name, role} <- [{"a", :owner}, {"b", :viewer}],
            do:
              insert(:project,
                name: name,
                project_users: [%{user: user, role: role}]
              )

      included =
        conn
        |> get(~p"/api/projects?include=members")
        |> assert_spec_response(200)
        |> Map.fetch!("included")

      [a, b] = Enum.map(projects, fn %{project_users: [pu]} -> pu end)

      assert included == [
               membership_record(a),
               user_record(user),
               membership_record(b)
             ]
    end

    test "a project the caller can't open is listed with its own fields only, whatever include asks",
         %{conn: conn, user: user} do
      user =
        Lightning.Repo.update!(Ecto.Changeset.change(user, mfa_enabled: false))

      owner = insert(:user, mfa_enabled: true)

      locked =
        insert(:project,
          name: "locked",
          requires_mfa: true,
          project_users: [
            %{user: user, role: :viewer},
            %{user: owner, role: :owner}
          ]
        )

      insert(:workflow, project: locked)

      response =
        conn
        |> get(~p"/api/projects?include=workflows,members,stats")
        |> assert_spec_response(200)

      url = LightningWeb.Endpoint.url()

      assert response["data"] == [
               %{
                 "type" => "projects",
                 "id" => locked.id,
                 "attributes" => %{
                   "name" => "locked",
                   "description" => nil,
                   "env" => "main",
                   "color" => nil,
                   "concurrency" => nil,
                   "history_retention_period" => nil,
                   "dataclip_retention_period" => nil,
                   "parent_id" => nil,
                   "scheduled_deletion" => nil,
                   "allow_support_access" => false,
                   "requires_mfa" => true,
                   "retention_policy" => "retain_all",
                   "inserted_at" => DateTime.to_iso8601(locked.inserted_at),
                   "updated_at" => DateTime.to_iso8601(locked.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{"self" => "#{url}/api/projects/#{locked.id}"}
               }
             ]

      assert response["included"] == []
    end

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
        |> assert_spec_response(200)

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
               |> assert_spec_response(200)
               |> Map.fetch!("data")
    end

    test "page links keep include", %{conn: conn, user: user} do
      for name <- ["a", "b"],
          do: insert(:project, name: name, project_users: [%{user: user}])

      links =
        conn
        |> get(~p"/api/projects?include=members&page_size=1")
        |> assert_spec_response(200)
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

    test "costs the same number of queries for one project as for several, sorted by last edit and searched",
         %{conn: conn, user: user} do
      list = fn ->
        conn
        |> get(
          ~p"/api/projects?include=workflows,members,stats&sort=-stats.last_updated_at&search=clinic"
        )
        |> assert_spec_response(200)
      end

      add_project = fn ->
        project =
          insert(:project,
            name: "Clinic #{System.unique_integer([:positive])}",
            project_users: [%{user: user}, %{user: insert(:user)}]
          )

        insert_list(2, :workflow, project: project)
      end

      add_project.()
      {_response, one_project} = count_queries(list)

      for _ <- 1..3, do: add_project.()
      assert {%{"data" => [_, _, _, _]}, ^one_project} = count_queries(list)
    end

    test "checks access once whatever it includes, and costs one query more per name",
         %{conn: conn, user: user} do
      project =
        insert(:project, project_users: [%{user: user}, %{user: insert(:user)}])

      insert(:workflow, project: project)

      queries = fn include ->
        {_response, count} =
          count_queries(fn ->
            conn
            |> get(~p"/api/projects?include=#{include}")
            |> assert_spec_response(200)
          end)

        count
      end

      plain = queries.("")

      # One query for the access rule, then one per name.
      for {include, extra} <- [
            {"stats", 2},
            {"workflows", 2},
            {"workflows,members", 3},
            {"workflows,members,stats", 4}
          ] do
        assert queries.(include) == plain + extra, include
      end
    end

    test "refuses a list with any value that isn't workflows, members or stats, the workflow list's own includes among them",
         %{conn: conn, user: user} do
      insert(:project, project_users: [%{user: user}])

      for value <- [
            "secrets",
            "workflows.stats",
            "workflows.last_work_order"
          ] do
        conn = get(conn, ~p"/api/projects?include=workflows,#{value}")

        assert_problem(conn, 400, :invalid_parameter, [
          %{
            "parameter" => "include",
            "code" => "invalid_include",
            "detail" =>
              "can't include #{value}; use workflows or members or stats"
          }
        ])

        assert_spec_response(conn, 400)
      end
    end
  end

  defp membership_record(project_user) do
    %{
      "type" => "project-memberships",
      "id" => project_user.id,
      "attributes" => %{"role" => Atom.to_string(project_user.role)},
      "relationships" => %{
        "project" => %{
          "data" => %{"type" => "projects", "id" => project_user.project_id}
        },
        "user" => %{"data" => %{"type" => "users", "id" => project_user.user_id}}
      }
    }
  end

  defp user_record(user) do
    %{
      "type" => "users",
      "id" => user.id,
      "attributes" => %{
        "first_name" => user.first_name,
        "last_name" => user.last_name,
        "email" => user.email
      }
    }
  end
end
