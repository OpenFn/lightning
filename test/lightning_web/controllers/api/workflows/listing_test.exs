defmodule LightningWeb.API.Workflows.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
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
          sort: "-last_work_order.last_activity",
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

  describe "sorting" do
    setup %{project: project} do
      workflow = fn name, activity ->
        workflow = insert(:workflow, project: project, name: name)

        for at <- activity,
            do: insert(:workorder, workflow: workflow, last_activity: at)

        workflow
      end

      # Ran before and after beta; only its latest work order counts.
      alpha =
        workflow.("alpha", [~U[2026-01-01 00:00:00Z], ~U[2026-01-04 00:00:00Z]])

      beta = workflow.("beta", [~U[2026-01-03 00:00:00Z]])

      # Ties with beta on its latest activity, so only their ids order them.
      gamma = workflow.("gamma", [~U[2026-01-03 00:00:00Z]])
      [tied_first, tied_second] = Enum.sort_by([beta, gamma], & &1.id)

      delta = workflow.("delta", [])
      etna = workflow.("etna", [])
      never_ran = Enum.sort_by([delta, etna], & &1.id)

      # Another project's workflow ran last of all and never shows.
      insert(:workorder,
        workflow: insert(:workflow),
        last_activity: ~U[2026-01-09 00:00:00Z]
      )

      %{
        alpha: alpha,
        beta: beta,
        gamma: gamma,
        delta: delta,
        etna: etna,
        tied: [tied_first, tied_second],
        never_ran: never_ran
      }
    end

    test "orders by each field either way, ties by id, and workflows that never ran last",
         %{conn: conn, project: project} = context do
      %{alpha: a, beta: b, gamma: g, delta: d, etna: e, tied: tied} = context
      never_ran = context.never_ran

      for {sort, expected} <- [
            {nil, [a, b, d, e, g]},
            {"-name", [g, e, d, b, a]},
            {"last_work_order.last_activity", tied ++ [a | never_ran]},
            {"-last_work_order.last_activity", [a | tied] ++ never_ran}
          ] do
        query = if sort, do: [sort: sort], else: []

        assert ids(list(conn, project, query)) == Enum.map(expected, & &1.id),
               inspect(sort)
      end
    end

    test "holds across pages, whose links keep the sort and the search",
         %{conn: conn, project: project} = context do
      # Matches no search for "a", so it is left out.
      insert(:workflow, project: project, name: "zzz")

      first =
        list(conn, project,
          sort: "-last_work_order.last_activity",
          search: "a",
          page_size: "2"
        )

      assert first["links"]["self"] ==
               "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/workflows?" <>
                 "page=1&page_size=2&search=a&sort=-last_work_order.last_activity"

      pages =
        Stream.unfold(first, fn
          nil ->
            nil

          page ->
            next = page["links"]["next"]
            {page, next && get_url(conn, next)}
        end)
        |> Enum.to_list()

      assert length(pages) == 3

      assert Enum.flat_map(pages, &ids/1) ==
               Enum.map(
                 [context.alpha | context.tied] ++ context.never_ran,
                 & &1.id
               )
    end
  end

  describe "searching" do
    test "finds a name containing the text, whatever its case, on a page the unsearched list wouldn't reach",
         %{conn: conn, project: project} do
      for n <- 1..10, do: insert(:workflow, project: project, name: "aaa #{n}")
      named = &insert(:workflow, project: project, name: &1)

      sync = named.("Zebra Sync")
      percent = named.("50% sample")
      underscore = named.("intake_v2")
      named.("500 sample")
      named.("intakeXv2")

      for {search, expected} <- [
            {"sync", [sync]},
            {"50%", [percent]},
            {"_v2", [underscore]},
            {"e_v", [underscore]}
          ] do
        assert ids(list(conn, project, search: search)) ==
                 Enum.map(expected, & &1.id),
               search
      end
    end

    test "never finds another project's or a deleted workflow",
         %{conn: conn, project: project} do
      mine = insert(:workflow, project: project, name: "sync one")
      insert(:workflow, name: "sync two")

      insert(:workflow,
        project: project,
        name: "sync three",
        deleted_at: DateTime.utc_now(:second)
      )

      assert ids(list(conn, project, search: "sync")) == [mine.id]
    end
  end

  describe "refusals" do
    test "a sort field it doesn't offer and two fields are each 400 at sort",
         %{conn: conn, project: project} do
      use =
        "use name or last_work_order.last_activity, with a leading - for descending"

      for {sort, detail} <- [
            {"updated_at", ~s(can't sort by "updated_at"; #{use})},
            {"-last_work_order.last_activity,name",
             "can sort by one field only; #{use}"}
          ] do
        conn = get(conn, ~p"/api/projects/#{project}/workflows?#{[sort: sort]}")

        assert_problem(conn, 400, :invalid_parameter, [
          %{
            "parameter" => "sort",
            "code" => "not_allowed",
            "detail" => detail
          }
        ])

        assert_spec_response(conn, 400)
      end
    end
  end

  describe "at 2022-03-01" do
    @describetag api_version: "2022-03-01"

    test "ignores sort and search, listing every workflow by name",
         %{conn: conn, project: project} do
      workflows =
        for name <- ~w(beta alpha),
            do: insert(:workflow, project: project, name: name)

      response =
        conn
        |> get(
          ~p"/api/projects/#{project}/workflows?#{[sort: "--bogus", search: "beta"]}"
        )
        |> json_response(200)

      assert Enum.map(response["workflows"], & &1["id"]) ==
               workflows |> Enum.sort_by(& &1.name) |> Enum.map(& &1.id)
    end
  end

  defp list(conn, project, query) do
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

  defp get_url(conn, url) do
    %URI{path: path, query: query} = URI.parse(url)

    conn
    |> get("#{path}?#{query}")
    |> assert_spec_response(200)
  end

  defp ids(page), do: Enum.map(page["data"], & &1["id"])
end
