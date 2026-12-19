defmodule LightningWeb.API.Workflows.IncludingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SpecHelpers
  import LightningWeb.API.ProblemHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    project = insert(:project, project_users: [%{user: user, role: :viewer}])

    workflow =
      insert(:workflow,
        project: project,
        name: "a full",
        state: :live,
        positions: %{"node" => %{"x" => 10, "y" => 20}}
      )

    credential =
      insert(:credential,
        name: "DHIS2 prod",
        schema: "dhis2",
        external_id: "ext-1",
        user: user,
        oauth_client: insert(:oauth_client, name: "Google")
      )
      |> with_body(%{body: %{"password" => "a-credential-secret"}})

    project_credential =
      insert(:project_credential, project: project, credential: credential)

    fallback = insert(:credential, name: "Fallback", schema: "http", user: user)
    insert(:project_credential, project: project, credential: fallback)

    keychain =
      insert(:keychain_credential,
        project: project,
        name: "per org",
        path: "$.org",
        default_credential: fallback
      )

    # Created out of name order, and listed in the order they were created.
    load =
      insert(:job,
        workflow: workflow,
        name: "load",
        adaptor: "@openfn/language-http@latest",
        body: "post('/x')",
        keychain_credential: keychain,
        inserted_at: ~U[2026-12-01 09:00:00Z]
      )

    extract =
      insert(:job,
        workflow: workflow,
        name: "extract",
        body: "get('/y')",
        project_credential: project_credential,
        inserted_at: ~U[2026-12-02 09:00:00Z]
      )

    cron =
      insert(:trigger,
        workflow: workflow,
        type: :cron,
        cron_expression: "0 * * * *",
        comment: "hourly",
        cron_cursor_job: extract,
        enabled: true,
        inserted_at: ~U[2026-12-01 09:00:00Z]
      )

    webhook =
      insert(:trigger,
        workflow: workflow,
        type: :webhook,
        custom_path: "intake",
        webhook_reply: :after_completion,
        webhook_response_config: %{success_code: 202, error_code: 500},
        enabled: false,
        inserted_at: ~U[2026-12-02 09:00:00Z]
      )

    from_trigger =
      insert(:edge,
        workflow: workflow,
        source_trigger: cron,
        target_job: extract,
        condition_type: :always,
        inserted_at: ~U[2026-12-01 09:00:00Z]
      )

    from_job =
      insert(:edge,
        workflow: workflow,
        source_job: extract,
        target_job: load,
        condition_type: :js_expression,
        condition_expression: "state.ok",
        condition_label: "when ok",
        enabled: false,
        inserted_at: ~U[2026-12-02 09:00:00Z]
      )

    %{
      project: project,
      workflow: workflow,
      empty: insert(:workflow, project: project, name: "b empty"),
      credential: credential,
      fallback: fallback,
      project_credential: project_credential,
      keychain: keychain,
      triggers: [cron, webhook],
      jobs: [load, extract],
      edges: [from_trigger, from_job]
    }
  end

  describe "listing with include" do
    test "puts triggers, jobs and edges on each workflow, each record whole in included",
         context do
      %{workflow: workflow, empty: empty} = context
      [cron, webhook] = context.triggers
      [load, extract] = context.jobs
      [from_trigger, from_job] = context.edges

      response = list(context, "triggers,jobs,edges")

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/projects/#{context.project.id}/workflows" <>
          "?include=triggers%2Cjobs%2Cedges&page=1&page_size=10"

      assert response == %{
               "data" => [
                 record(
                   workflow,
                   "live",
                   %{"node" => %{"x" => 10, "y" => 20}},
                   %{
                     "triggers" => to_many("triggers", [cron, webhook]),
                     "jobs" => to_many("jobs", [load, extract]),
                     "edges" => to_many("edges", [from_trigger, from_job])
                   }
                 ),
                 record(empty, "draft", nil, %{
                   "triggers" => %{"data" => []},
                   "jobs" => %{"data" => []},
                   "edges" => %{"data" => []}
                 })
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
               },
               "included" => [
                 %{
                   "type" => "triggers",
                   "id" => cron.id,
                   "attributes" => %{
                     "type" => "cron",
                     "enabled" => true,
                     "cron_expression" => "0 * * * *",
                     "comment" => "hourly",
                     "custom_path" => nil,
                     "webhook_reply" => nil,
                     "webhook_response_config" => nil
                   },
                   "relationships" => %{
                     "cron_cursor_job" => to_one("jobs", extract)
                   }
                 },
                 %{
                   "type" => "triggers",
                   "id" => webhook.id,
                   "attributes" => %{
                     "type" => "webhook",
                     "enabled" => false,
                     "cron_expression" => nil,
                     "comment" => nil,
                     "custom_path" => "intake",
                     "webhook_reply" => "after_completion",
                     "webhook_response_config" => %{
                       "success_code" => 202,
                       "error_code" => 500
                     }
                   },
                   "relationships" => %{"cron_cursor_job" => %{"data" => nil}}
                 },
                 %{
                   "type" => "jobs",
                   "id" => load.id,
                   "attributes" => %{
                     "name" => "load",
                     "adaptor" => "@openfn/language-http@latest",
                     "body" => "post('/x')"
                   },
                   "relationships" => %{
                     "project_credential" => %{"data" => nil},
                     "keychain_credential" =>
                       to_one("keychain-credentials", context.keychain)
                   }
                 },
                 %{
                   "type" => "jobs",
                   "id" => extract.id,
                   "attributes" => %{
                     "name" => "extract",
                     "adaptor" => "@openfn/language-common@latest",
                     "body" => "get('/y')"
                   },
                   "relationships" => %{
                     "project_credential" =>
                       to_one("project-credentials", context.project_credential),
                     "keychain_credential" => %{"data" => nil}
                   }
                 },
                 %{
                   "type" => "edges",
                   "id" => from_trigger.id,
                   "attributes" => %{
                     "condition_type" => "always",
                     "condition_expression" => nil,
                     "condition_label" => nil,
                     "enabled" => true
                   },
                   "relationships" => %{
                     "source" => to_one("triggers", cron),
                     "target" => to_one("jobs", extract)
                   }
                 },
                 %{
                   "type" => "edges",
                   "id" => from_job.id,
                   "attributes" => %{
                     "condition_type" => "js_expression",
                     "condition_expression" => "state.ok",
                     "condition_label" => "when ok",
                     "enabled" => false
                   },
                   "relationships" => %{
                     "source" => to_one("jobs", extract),
                     "target" => to_one("jobs", load)
                   }
                 }
               ]
             }
    end

    test "includes each job's project and keychain credentials with the credentials they point at, and the jobs that name them",
         context do
      %{
        credential: credential,
        fallback: fallback,
        keychain: keychain,
        project_credential: pc
      } = context

      [load, extract] = context.jobs

      response =
        list(context, "jobs.project_credential,jobs.keychain_credential")

      project = to_one("projects", context.project)

      assert Enum.map(response["data"], & &1["relationships"]) == [
               %{
                 "project" => project,
                 "jobs" => to_many("jobs", [load, extract])
               },
               %{"project" => project, "jobs" => %{"data" => []}}
             ]

      assert response["included"]
             |> Enum.reject(&(&1["type"] == "jobs")) == [
               %{
                 "type" => "project-credentials",
                 "id" => pc.id,
                 "attributes" => %{
                   "inserted_at" => DateTime.to_iso8601(pc.inserted_at),
                   "updated_at" => DateTime.to_iso8601(pc.updated_at)
                 },
                 "relationships" => %{
                   "project" => to_one("projects", context.project),
                   "credential" => to_one("credentials", credential)
                 }
               },
               %{
                 "type" => "credentials",
                 "id" => credential.id,
                 "attributes" => %{
                   "name" => "DHIS2 prod",
                   "schema" => "dhis2",
                   "external_id" => "ext-1",
                   "oauth_client_name" => "Google",
                   "inserted_at" => DateTime.to_iso8601(credential.inserted_at),
                   "updated_at" => DateTime.to_iso8601(credential.updated_at)
                 }
               },
               %{
                 "type" => "keychain-credentials",
                 "id" => keychain.id,
                 "attributes" => %{
                   "name" => "per org",
                   "path" => "$.org",
                   "inserted_at" => DateTime.to_iso8601(keychain.inserted_at),
                   "updated_at" => DateTime.to_iso8601(keychain.updated_at)
                 },
                 "relationships" => %{
                   "project" => to_one("projects", context.project),
                   "default_credential" => to_one("credentials", fallback)
                 }
               },
               %{
                 "type" => "credentials",
                 "id" => fallback.id,
                 "attributes" => %{
                   "name" => "Fallback",
                   "schema" => "http",
                   "external_id" => nil,
                   "oauth_client_name" => nil,
                   "inserted_at" => DateTime.to_iso8601(fallback.inserted_at),
                   "updated_at" => DateTime.to_iso8601(fallback.updated_at)
                 }
               }
             ]

      assert response["links"]["self"] =~
               "include=jobs.project_credential%2Cjobs.keychain_credential"
    end

    test "gives an edge saved without a target a null target", context do
      [_load, extract] = context.jobs

      edge =
        insert(:edge,
          workflow: context.workflow,
          source_job: extract,
          target_job: nil,
          condition_type: :on_job_failure,
          inserted_at: ~U[2026-12-03 09:00:00Z]
        )

      response = list(context, "edges")

      assert Enum.find(response["included"], &(&1["id"] == edge.id)) == %{
               "type" => "edges",
               "id" => edge.id,
               "attributes" => %{
                 "condition_type" => "on_job_failure",
                 "condition_expression" => nil,
                 "condition_label" => nil,
                 "enabled" => true
               },
               "relationships" => %{
                 "source" => to_one("jobs", extract),
                 "target" => %{"data" => nil}
               }
             }
    end

    test "always carries its project, and only the other relationships asked for; one not asked for is absent",
         context do
      for {include, names, types} <- [
            {nil, ["project"], []},
            {"triggers", ["project", "triggers"], ["triggers", "triggers"]},
            {"jobs", ["jobs", "project"], ["jobs", "jobs"]},
            {"edges", ["edges", "project"], ["edges", "edges"]},
            {"jobs.project_credential", ["jobs", "project"],
             ["jobs", "jobs", "project-credentials", "credentials"]},
            {"jobs.keychain_credential", ["jobs", "project"],
             ["jobs", "jobs", "keychain-credentials", "credentials"]}
          ] do
        response = list(context, include)

        for record <- response["data"] do
          assert Map.keys(record["relationships"]) == names, "include=#{include}"
        end

        assert Enum.map(response["included"], & &1["type"]) == types,
               "include=#{include}"
      end
    end

    test "never sends a credential's body or an OAuth client's secret",
         context do
      conn =
        get(
          context.conn,
          ~p"/api/projects/#{context.project}/workflows?include=triggers,jobs,edges,jobs.project_credential,jobs.keychain_credential"
        )

      assert_spec_response(conn, 200)

      refute conn.resp_body =~ "a-credential-secret"
      refute conn.resp_body =~ context.credential.oauth_client.client_secret
      refute conn.resp_body =~ "credential_bodies"
    end

    test "refuses a list with any value it doesn't offer",
         context do
      allowed =
        "use triggers or jobs or edges or jobs.project_credential or jobs.keychain_credential" <>
          " or stats or last_work_order"

      for value <- [
            "triggers,secrets",
            "stats.workflow",
            "last_run",
            "jobs.workflow"
          ] do
        unknown = value |> String.split(",") |> List.last()

        context.conn
        |> get(~p"/api/projects/#{context.project}/workflows?include=#{value}")
        |> assert_problem(400, :invalid_parameter, [
          %{
            "parameter" => "include",
            "code" => "invalid_include",
            "detail" => "can't include #{unknown}; #{allowed}"
          }
        ])
      end
    end
  end

  defp list(%{conn: conn, project: project}, include) do
    query = if include, do: [include: include], else: []

    conn
    |> get(~p"/api/projects/#{project}/workflows?#{query}")
    |> assert_spec_response(200)
  end

  defp record(workflow, state, positions, relationships) do
    %{
      "type" => "workflows",
      "id" => workflow.id,
      "attributes" => %{
        "name" => workflow.name,
        "lock_version" => workflow.lock_version,
        "concurrency" => workflow.concurrency,
        "enable_job_logs" => workflow.enable_job_logs,
        "positions" => positions,
        "state" => state,
        "inserted_at" => DateTime.to_iso8601(workflow.inserted_at),
        "updated_at" => DateTime.to_iso8601(workflow.updated_at)
      },
      "relationships" =>
        Map.put(relationships, "project", %{
          "data" => %{"type" => "projects", "id" => workflow.project_id}
        })
    }
  end

  defp to_one(type, record),
    do: %{"data" => %{"type" => type, "id" => record.id}}

  defp to_many(type, records),
    do: %{"data" => Enum.map(records, &%{"type" => type, "id" => &1.id})}
end
