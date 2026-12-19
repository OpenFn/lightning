defmodule LightningWeb.API.Workflows.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SpecHelpers
  import Lightning.QueryCountHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    %{project: insert(:project, project_users: [%{user: user, role: :viewer}])}
  end

  describe "listing" do
    test "answers the project's workflows by name, with each trigger's enabled for telling live from paused",
         %{conn: conn, project: project} do
      paused =
        insert(:workflow,
          project: project,
          name: "Stripe to ledger",
          concurrency: 2,
          enable_job_logs: false
        )

      paused_trigger = insert(:trigger, workflow: paused, enabled: false)

      live = insert(:workflow, project: project, name: "Nightly payments")

      off =
        insert(:trigger,
          workflow: live,
          enabled: false,
          inserted_at: ~U[2026-12-01 09:00:00Z]
        )

      on =
        insert(:trigger,
          workflow: live,
          enabled: true,
          inserted_at: ~U[2026-12-02 09:00:00Z]
        )

      response = list(conn, project, include: "triggers")

      url = LightningWeb.Endpoint.url()

      page_url =
        "#{url}/api/projects/#{project.id}/workflows?include=triggers&page=1&page_size=10"

      trigger = fn trigger ->
        %{
          "type" => "triggers",
          "id" => trigger.id,
          "attributes" => %{
            "type" => "webhook",
            "enabled" => trigger.enabled,
            "cron_expression" => nil,
            "comment" => nil,
            "custom_path" => nil,
            "webhook_reply" => nil,
            "webhook_response_config" => nil
          },
          "relationships" => %{"cron_cursor_job" => %{"data" => nil}}
        }
      end

      triggers = fn triggers ->
        %{
          "triggers" => %{
            "data" => Enum.map(triggers, &%{"type" => "triggers", "id" => &1.id})
          }
        }
      end

      assert response == %{
               "data" => [
                 record(live, triggers.([off, on])),
                 record(paused, triggers.([paused_trigger]))
               ],
               "included" => Enum.map([off, on, paused_trigger], trigger),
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

    test "leaves out deleted workflows and other projects' workflows",
         %{conn: conn, project: project} do
      bare = insert(:workflow, project: project, name: "no triggers")

      deleted =
        insert(:simple_workflow,
          project: project,
          deleted_at: DateTime.utc_now(:second)
        )

      elsewhere = insert(:simple_workflow)

      conn = get(conn, ~p"/api/projects/#{project}/workflows")

      assert assert_spec_response(conn, 200)["data"] == [record(bare)]
      refute conn.resp_body =~ deleted.id
      refute conn.resp_body =~ elsewhere.id
    end

    test "lists by name A to Z, whatever order they went in",
         %{conn: conn, project: project} do
      names = ~w(zulu alpha mike)
      for name <- names, do: insert(:workflow, project: project, name: name)

      assert list(conn, project)["data"]
             |> Enum.map(& &1["attributes"]["name"]) == Enum.sort(names)
    end

    test "page links keep include, search and sort, and drop enabled, which it ignores",
         %{conn: conn, project: project} do
      for name <- ~w(sync-c other sync-a),
          do: insert(:workflow, project: project, name: name)

      response =
        list(conn, project,
          enabled: "true",
          search: "sync",
          sort: "-name",
          include: "triggers,jobs",
          page: "2",
          page_size: "1"
        )

      link = fn page ->
        "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/workflows?" <>
          "include=triggers%2Cjobs&page=#{page}&page_size=1&search=sync&sort=-name"
      end

      assert Enum.map(response["data"], & &1["attributes"]["name"]) == ["sync-a"]

      assert response["links"] == %{
               "self" => link.(2),
               "first" => link.(1),
               "last" => link.(2),
               "next" => nil,
               "prev" => link.(1)
             }
    end

    test "costs the same number of queries for one workflow as for several, with every include, sorted by last activity and searched",
         %{conn: conn, project: project} do
      dataclip = insert(:dataclip, project: project)

      add_workflow = fn ->
        workflow =
          insert(:simple_workflow,
            project: project,
            name: "Sync #{System.unique_integer([:positive])}"
          )

        insert(:trigger, workflow: workflow, enabled: false)

        insert(:workorder,
          workflow: workflow,
          dataclip: dataclip,
          state: :failed
        )

        insert(:job,
          workflow: workflow,
          project_credential:
            insert(:project_credential,
              project: project,
              credential: build(:credential, oauth_client: build(:oauth_client))
            )
        )

        insert(:job,
          workflow: workflow,
          keychain_credential:
            insert(:keychain_credential,
              project: project,
              default_credential: build(:credential)
            )
        )
      end

      list = fn ->
        list(conn, project,
          include:
            "triggers,jobs,edges,jobs.project_credential,jobs.keychain_credential," <>
              "stats,last_work_order",
          sort: "-last_work_order.last_activity,name",
          search: "sync",
          page_size: "100"
        )
      end

      add_workflow.()
      {_response, one_workflow} = count_queries(list)

      for _ <- 1..3, do: add_workflow.()
      assert {%{"data" => [_, _, _, _]}, ^one_workflow} = count_queries(list)
    end
  end

  defp list(conn, project, query \\ []) do
    conn
    |> get(~p"/api/projects/#{project}/workflows?#{query}")
    |> assert_spec_response(200)
  end

  defp record(workflow, relationships \\ %{}) do
    %{
      "type" => "workflows",
      "id" => workflow.id,
      "attributes" => %{
        "name" => workflow.name,
        "lock_version" => workflow.lock_version,
        "concurrency" => workflow.concurrency,
        "enable_job_logs" => workflow.enable_job_logs,
        "positions" => nil,
        "state" => "draft",
        "inserted_at" => DateTime.to_iso8601(workflow.inserted_at),
        "updated_at" => DateTime.to_iso8601(workflow.updated_at)
      },
      "relationships" =>
        Map.put(relationships, "project", %{
          "data" => %{"type" => "projects", "id" => workflow.project_id}
        })
    }
  end
end
