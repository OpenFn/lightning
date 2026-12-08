defmodule LightningWeb.API.V3.Workflows.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    %{project: insert(:project, project_users: [%{user: user, role: :viewer}])}
  end

  describe "listing" do
    test "answers the project's workflows by name, each enabled when one of its triggers is",
         %{conn: conn, project: project} do
      paused =
        insert(:workflow,
          project: project,
          name: "Stripe to ledger",
          concurrency: 2,
          enable_job_logs: false
        )

      insert(:trigger, workflow: paused, enabled: false)

      live = insert(:workflow, project: project, name: "Nightly payments")
      insert(:trigger, workflow: live, enabled: false)
      insert(:trigger, workflow: live, enabled: true)

      response = list(conn, project)

      url = LightningWeb.Endpoint.url()

      page_url =
        "#{url}/api/v3/projects/#{project.id}/workflows?page=1&page_size=10"

      assert response == %{
               "data" => [record(live, true), record(paused, false)],
               "included" => [],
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

    test "leaves out deleted workflows and other projects' workflows; one with no triggers isn't enabled",
         %{conn: conn, project: project} do
      bare = insert(:workflow, project: project, name: "no triggers")

      deleted =
        insert(:simple_workflow,
          project: project,
          deleted_at: DateTime.utc_now(:second)
        )

      elsewhere = insert(:simple_workflow)

      conn = get(conn, ~p"/api/v3/projects/#{project}/workflows")

      assert json_response(conn, 200)["data"] == [record(bare, false)]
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

    test "page links keep include, and drop enabled, search and sort, which it ignores",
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
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/workflows?" <>
          "include=triggers%2Cjobs&page=#{page}&page_size=1"
      end

      assert Enum.map(response["data"], & &1["attributes"]["name"]) == ["sync-a"]

      assert response["links"] == %{
               "self" => link.(2),
               "first" => link.(1),
               "last" => link.(3),
               "next" => link.(3),
               "prev" => link.(1)
             }
    end

    test "costs the same number of queries for one workflow as for several",
         %{conn: conn, project: project} do
      add_workflow = fn ->
        workflow = insert(:simple_workflow, project: project)
        insert(:trigger, workflow: workflow, enabled: false)
      end

      list = fn ->
        list(conn, project, include: "triggers,jobs,edges", page_size: "100")
      end

      add_workflow.()
      {_response, one_workflow} = count_queries(list)

      for _ <- 1..3, do: add_workflow.()
      assert {%{"data" => [_, _, _, _]}, ^one_workflow} = count_queries(list)
    end
  end

  defp list(conn, project, query \\ []) do
    conn
    |> get(~p"/api/v3/projects/#{project}/workflows?#{query}")
    |> json_response(200)
  end

  defp record(workflow, enabled) do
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
      "relationships" => %{}
    }
  end
end
