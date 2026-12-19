defmodule LightningWeb.API.Projects.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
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
                 "id" => project.id,
                 "links" => %{"self" => url},
                 "relationships" => %{},
                 "type" => "projects"
               },
               "included" => [],
               "links" => %{"self" => url}
             }
    end

    test "a sandbox shows its parent and its own env, or null when it has none",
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
        attributes =
          conn
          |> get(~p"/api/projects/#{id}")
          |> json_response(200)
          |> get_in(["data", "attributes"])

        assert Map.take(attributes, ["env", "parent_id"]) == %{
                 "env" => env,
                 "parent_id" => parent.id
               }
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
               "color" => nil,
               "concurrency" => nil,
               "history_retention_period" => nil,
               "dataclip_retention_period" => nil,
               "parent_id" => nil,
               "scheduled_deletion" => nil,
               "allow_support_access" => false,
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

    # A project scheduled for deletion is 409 here, so `scheduled_deletion`
    # is null on every project this route shows.
    test "shows the project with every attribute set", %{conn: conn, user: user} do
      project =
        insert(:project,
          description: "Patient intake to DHIS2",
          env: "production",
          color: "#4f46e5",
          concurrency: 3,
          retention_policy: :retain_with_errors,
          history_retention_period: 90,
          dataclip_retention_period: 14,
          allow_support_access: true,
          project_users: [%{user: user, role: :viewer}]
        )

      url = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"

      response =
        conn
        |> get(~p"/api/projects/#{project.id}")
        |> assert_spec_response(200)

      assert response == %{
               "data" => %{
                 "type" => "projects",
                 "id" => project.id,
                 "attributes" => %{
                   "name" => project.name,
                   "description" => "Patient intake to DHIS2",
                   "env" => "production",
                   "color" => "#4f46e5",
                   "concurrency" => 3,
                   "history_retention_period" => 90,
                   "dataclip_retention_period" => 14,
                   "parent_id" => nil,
                   "scheduled_deletion" => nil,
                   "allow_support_access" => true,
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

  describe "showing with include, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "puts the project's workflows, members and stats on it, and each record once in included",
         %{conn: conn, user: user} do
      colleague = insert(:user, first_name: "Ada", last_name: "Lovelace")

      project =
        insert(:project,
          project_users: [
            %{user: user, role: :owner},
            %{user: colleague, role: :viewer}
          ]
        )

      workflow =
        insert(:workflow, project: project, name: "Nightly payments")

      insert(:workflow, project: project, deleted_at: DateTime.utc_now(:second))

      memberships = Enum.sort_by(project.project_users, & &1.user.email)

      response =
        conn
        |> get(~p"/api/projects/#{project}?include=workflows,members,stats")
        |> assert_spec_response(200)

      assert response["data"]["relationships"] == %{
               "workflows" => %{
                 "data" => [%{"type" => "workflows", "id" => workflow.id}]
               },
               "members" => %{
                 "data" =>
                   for(
                     pu <- memberships,
                     do: %{"type" => "project-memberships", "id" => pu.id}
                   )
               },
               "stats" => %{
                 "data" => %{"type" => "project-stats", "id" => project.id}
               }
             }

      assert response["included"] ==
               [
                 %{
                   "type" => "workflows",
                   "id" => workflow.id,
                   "attributes" => %{
                     "name" => "Nightly payments",
                     "lock_version" => workflow.lock_version,
                     "concurrency" => workflow.concurrency,
                     "enable_job_logs" => workflow.enable_job_logs,
                     "positions" => workflow.positions,
                     "state" => to_string(workflow.state),
                     "inserted_at" => DateTime.to_iso8601(workflow.inserted_at),
                     "updated_at" => DateTime.to_iso8601(workflow.updated_at)
                   },
                   "relationships" => %{
                     "project" => %{
                       "data" => %{"type" => "projects", "id" => project.id}
                     }
                   }
                 }
               ] ++
                 Enum.map(memberships, &membership_record/1) ++
                 Enum.map(memberships, &user_record(&1.user)) ++
                 [
                   %{
                     "type" => "project-stats",
                     "id" => project.id,
                     "attributes" => %{
                       "workflows_count" => 1,
                       "collaborators_count" => 2,
                       "last_updated_at" =>
                         DateTime.to_iso8601(workflow.updated_at)
                     }
                   }
                 ]
    end

    test "gives the project and its included records as the list gives them, for each include and all three",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          project_users: [%{user: user, role: :editor}, %{user: insert(:user)}]
        )

      insert_list(2, :workflow, project: project)

      for include <- ["workflows", "members", "stats", "workflows,members,stats"] do
        shown =
          conn
          |> get(~p"/api/projects/#{project}?include=#{include}")
          |> assert_spec_response(200)

        listed =
          conn
          |> get(~p"/api/projects?include=#{include}")
          |> assert_spec_response(200)

        assert [shown["data"]] == listed["data"], include
        assert shown["included"] == listed["included"], include
      end
    end

    test "an empty relationship is an empty list", %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user}])

      response =
        conn
        |> get(~p"/api/projects/#{project}?include=workflows")
        |> assert_spec_response(200)

      assert response["data"]["relationships"] == %{
               "workflows" => %{"data" => []}
             }

      assert response["included"] == []
    end

    test "checks access once whatever it includes, and costs one query more per name",
         %{conn: conn, user: user} do
      project =
        insert(:project, project_users: [%{user: user}, %{user: insert(:user)}])

      insert_list(2, :workflow, project: project)

      queries = fn include ->
        {_response, count} =
          count_queries(fn ->
            conn
            |> get(~p"/api/projects/#{project}?include=#{include}")
            |> assert_spec_response(200)
          end)

        count
      end

      plain = queries.("")

      for {include, extra} <- [
            {"stats", 2},
            {"workflows", 2},
            {"workflows,members", 3},
            {"workflows,members,stats", 4}
          ] do
        assert queries.(include) == plain + extra, include
      end
    end

    test "refuses any value that isn't workflows, members or stats",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user}])

      conn = get(conn, ~p"/api/projects/#{project}?include=workflows,secrets")

      assert_problem(conn, 400, :invalid_parameter, [
        %{
          "parameter" => "include",
          "code" => "invalid_include",
          "detail" => "can't include secrets; use workflows or members or stats"
        }
      ])

      assert_spec_response(conn, 400)
    end
  end

  describe "showing with include, at 2022-03-01" do
    setup [:assign_bearer_for_api]

    test "reads the names it knows and ignores the rest, as v2.20.1 ignored include",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user}])
      workflow = insert(:workflow, project: project)

      response =
        conn
        |> get(~p"/api/projects/#{project}?include=workflows,secrets")
        |> json_response(200)

      assert response["data"]["relationships"] == %{
               "workflows" => %{
                 "data" => [%{"type" => "workflows", "id" => workflow.id}]
               }
             }

      assert Enum.map(response["included"], &{&1["type"], &1["id"]}) == [
               {"workflows", workflow.id}
             ]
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
