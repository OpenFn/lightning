defmodule LightningWeb.API.Projects.IncludingStatsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SpecHelpers
  import Lightning.Factories

  alias Lightning.Projects

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "listing with stats" do
    test "puts each project's counts and last update in included, for a viewer too",
         %{conn: conn, user: user} do
      busy =
        insert(:project,
          name: "busy",
          project_users: [
            %{user: user, role: :viewer},
            %{user: insert(:user), role: :owner},
            %{user: insert(:user), role: :editor}
          ]
        )

      empty =
        insert(:project, name: "empty", project_users: [%{user: user}])

      insert(:workflow, project: busy, updated_at: ago(3, :day))
      newer = insert(:workflow, project: busy, updated_at: ago(2, :day))

      # A deleted workflow, changed since, counts for nothing.
      insert(:workflow,
        project: busy,
        updated_at: ago(1, :minute),
        deleted_at: ago(1, :minute)
      )

      # Another project's workflow, changed later than any of these.
      stranger = insert(:project, project_users: [%{user: insert(:user)}])
      insert(:workflow, project: stranger, updated_at: ago(30, :second))

      response =
        conn
        |> get(~p"/api/projects?include=stats")
        |> assert_spec_response(200)

      assert Enum.map(response["data"], & &1["relationships"]) == [
               %{"stats" => to_one("project-stats", busy)},
               %{"stats" => to_one("project-stats", empty)}
             ]

      assert response["included"] == [
               %{
                 "type" => "project-stats",
                 "id" => busy.id,
                 "attributes" => %{
                   "workflows_count" => 2,
                   "collaborators_count" => 3,
                   "last_updated_at" => iso(newer.updated_at)
                 }
               },
               %{
                 "type" => "project-stats",
                 "id" => empty.id,
                 "attributes" => %{
                   "workflows_count" => 0,
                   "collaborators_count" => 1,
                   "last_updated_at" => nil
                 }
               }
             ]

      assert response["links"]["self"] =~ "include=stats"
    end

    test "comes beside workflows and members, each record once",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      [membership] = project.project_users
      workflow = insert(:workflow, project: project)

      response =
        conn
        |> get(~p"/api/projects?include=workflows,members,stats")
        |> assert_spec_response(200)

      assert [%{"relationships" => relationships}] = response["data"]

      assert relationships == %{
               "workflows" => %{"data" => [to_ref("workflows", workflow)]},
               "members" => %{
                 "data" => [to_ref("project-memberships", membership)]
               },
               "stats" => to_one("project-stats", project)
             }

      assert Enum.map(response["included"], &{&1["type"], &1["id"]}) == [
               {"workflows", workflow.id},
               {"project-memberships", membership.id},
               {"users", user.id},
               {"project-stats", project.id}
             ]
    end

    test "counts workflows, collaborators and last update as the dashboard's project table does",
         %{conn: conn, user: user} do
      projects =
        for {name, workflows} <- [{"a", 0}, {"b", 1}, {"c", 2}] do
          project =
            insert(:project,
              name: name,
              project_users: [%{user: user}, %{user: insert(:user)}]
            )

          insert_list(workflows, :workflow, project: project)

          # Deleted workflows count on neither side.
          insert(:workflow, project: project, deleted_at: ago(1, :hour))
          project
        end

      included =
        conn
        |> get(~p"/api/projects?include=stats")
        |> assert_spec_response(200)
        |> Map.fetch!("included")

      overview =
        for row <- Projects.get_projects_overview(user) do
          %{
            "type" => "project-stats",
            "id" => row.id,
            "workflows_count" => row.workflows_count,
            "collaborators_count" => row.collaborators_count,
            "last_updated_at" => row.last_updated_at && iso(row.last_updated_at)
          }
        end

      assert length(overview) == length(projects)

      assert Enum.map(included, fn stats ->
               Map.merge(stats["attributes"], Map.take(stats, ["type", "id"]))
             end) == overview
    end
  end

  describe "listing with stats at 2022-03-01" do
    test "gives the same records as 2026-12-01", %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user}])
      insert(:workflow, project: project)

      [old, new] =
        for version <- ["2022-03-01", "2026-12-01"] do
          conn
          |> put_req_header("lightning-api-version", version)
          |> get(~p"/api/projects?include=stats")
          |> json_response(200)
        end

      assert Map.take(old, ["data", "included"]) ==
               Map.take(new, ["data", "included"])

      assert [%{"type" => "project-stats"}] = old["included"]
    end
  end

  defp ago(n, unit), do: DateTime.add(DateTime.utc_now(), -n, unit)

  defp iso(at), do: DateTime.to_iso8601(at)

  defp to_ref(type, record), do: %{"type" => type, "id" => record.id}

  defp to_one(type, record), do: %{"data" => to_ref(type, record)}
end
