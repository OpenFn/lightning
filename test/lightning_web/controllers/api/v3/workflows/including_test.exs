defmodule LightningWeb.API.V3.Workflows.IncludingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    project = insert(:project, project_users: [%{user: user, role: :viewer}])

    workflow = insert(:workflow, project: project, name: "a full")

    trigger =
      insert(:trigger,
        workflow: workflow,
        type: :cron,
        cron_expression: "0 * * * *",
        enabled: true
      )

    # Inserted out of name order, and listed by name.
    load =
      insert(:job,
        workflow: workflow,
        name: "load",
        adaptor: "@openfn/language-http@latest"
      )

    extract =
      insert(:job,
        workflow: workflow,
        name: "extract",
        project_credential: build(:project_credential)
      )

    from_trigger =
      insert(:edge,
        workflow: workflow,
        source_trigger: trigger,
        target_job: extract,
        condition_type: :always,
        inserted_at: ~U[2026-12-01 09:00:00Z]
      )

    from_job =
      insert(:edge,
        workflow: workflow,
        source_job: extract,
        target_job: load,
        condition_type: :on_job_success,
        enabled: false,
        inserted_at: ~U[2026-12-02 09:00:00Z]
      )

    %{
      project: project,
      workflow: workflow,
      empty: insert(:workflow, project: project, name: "b empty"),
      trigger: trigger,
      jobs: [extract, load],
      edges: [from_trigger, from_job]
    }
  end

  describe "listing with include" do
    test "puts triggers, jobs and edges on each workflow and each record in included",
         context do
      %{workflow: workflow, empty: empty, trigger: trigger} = context
      [extract, load] = context.jobs
      [from_trigger, from_job] = context.edges

      response = list(context, "triggers,jobs,edges")

      relationships = [
        %{
          "triggers" => %{"data" => [identifier("triggers", trigger)]},
          "jobs" => %{
            "data" => [
              identifier("jobs", extract),
              identifier("jobs", load)
            ]
          },
          "edges" => %{
            "data" => [
              identifier("edges", from_trigger),
              identifier("edges", from_job)
            ]
          }
        },
        %{
          "triggers" => %{"data" => []},
          "jobs" => %{"data" => []},
          "edges" => %{"data" => []}
        }
      ]

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{context.project.id}/workflows" <>
          "?include=triggers%2Cjobs%2Cedges&page=1&page_size=10"

      assert response == %{
               "data" =>
                 Enum.zip_with(
                   [{workflow, true}, {empty, false}],
                   relationships,
                   fn {record, enabled}, relationships ->
                     record(record, enabled, relationships)
                   end
                 ),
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
               },
               "included" => [
                 %{
                   "type" => "triggers",
                   "id" => trigger.id,
                   "attributes" => %{
                     "type" => "cron",
                     "enabled" => true,
                     "cron_expression" => "0 * * * *"
                   }
                 },
                 %{
                   "type" => "jobs",
                   "id" => extract.id,
                   "attributes" => %{
                     "name" => "extract",
                     "adaptor" => "@openfn/language-common@latest"
                   }
                 },
                 %{
                   "type" => "jobs",
                   "id" => load.id,
                   "attributes" => %{
                     "name" => "load",
                     "adaptor" => "@openfn/language-http@latest"
                   }
                 },
                 %{
                   "type" => "edges",
                   "id" => from_trigger.id,
                   "attributes" => %{
                     "condition_type" => "always",
                     "enabled" => true
                   },
                   "relationships" => %{
                     "source" => %{"data" => identifier("triggers", trigger)},
                     "target" => %{"data" => identifier("jobs", extract)}
                   }
                 },
                 %{
                   "type" => "edges",
                   "id" => from_job.id,
                   "attributes" => %{
                     "condition_type" => "on_job_success",
                     "enabled" => false
                   },
                   "relationships" => %{
                     "source" => %{"data" => identifier("jobs", extract)},
                     "target" => %{"data" => identifier("jobs", load)}
                   }
                 }
               ]
             }
    end

    test "carries only the relationships asked for; one not asked for is absent",
         context do
      for {include, names, types} <- [
            {nil, [], []},
            {"triggers", ["triggers"], ["triggers"]},
            {"jobs", ["jobs"], ["jobs", "jobs"]},
            {"edges", ["edges"], ["edges", "edges"]}
          ] do
        response = list(context, include)

        for record <- response["data"] do
          assert Map.keys(record["relationships"]) == names, "include=#{include}"
        end

        assert Enum.map(response["included"], & &1["type"]) == types,
               "include=#{include}"
      end
    end

    test "never sends a job's body or credential", context do
      conn =
        get(
          context.conn,
          ~p"/api/v3/projects/#{context.project}/workflows?include=jobs"
        )

      for job <- context.jobs do
        refute conn.resp_body =~ job.body
      end

      refute conn.resp_body =~ "credential"
    end

    test "refuses a list with any value that isn't triggers, jobs or edges, stats and last_run included",
         context do
      for {include, detail} <- [
            {"triggers,secrets",
             "can't include secrets; use triggers or jobs or edges"},
            {"stats", "can't include stats; use triggers or jobs or edges"},
            {"last_run",
             "can't include last_run; use triggers or jobs or edges"},
            {"jobs.workflow",
             "can't include jobs.workflow; use triggers or jobs or edges"}
          ] do
        context.conn
        |> get(
          ~p"/api/v3/projects/#{context.project}/workflows?include=#{include}"
        )
        |> assert_problem(400, :invalid_parameter, [
          %{
            "parameter" => "include",
            "code" => "invalid_include",
            "detail" => detail
          }
        ])
      end
    end
  end

  defp list(%{conn: conn, project: project}, include) do
    query = if include, do: [include: include], else: []

    conn
    |> get(~p"/api/v3/projects/#{project}/workflows?#{query}")
    |> json_response(200)
  end

  defp record(workflow, enabled, relationships) do
    %{
      "type" => "workflows",
      "id" => workflow.id,
      "attributes" => %{
        "name" => workflow.name,
        "enabled" => enabled,
        "lock_version" => workflow.lock_version,
        "concurrency" => workflow.concurrency,
        "enable_job_logs" => workflow.enable_job_logs,
        "inserted_at" => DateTime.to_iso8601(workflow.inserted_at),
        "updated_at" => DateTime.to_iso8601(workflow.updated_at)
      },
      "relationships" => relationships
    }
  end

  defp identifier(type, record), do: %{"type" => type, "id" => record.id}
end
