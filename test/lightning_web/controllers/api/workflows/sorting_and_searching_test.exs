defmodule LightningWeb.API.Workflows.SortingAndSearchingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  setup %{user: user} do
    %{project: insert(:project, project_users: [%{user: user, role: :viewer}])}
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
            {"name", [a, b, d, e, g]},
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

    test "comes with a sort and an include", %{conn: conn, project: project} do
      dataclip = insert(:dataclip, project: project)
      older = insert(:simple_workflow, project: project, name: "sync a")
      newer = insert(:simple_workflow, project: project, name: "sync b")
      insert(:simple_workflow, project: project, name: "other")

      work_order = fn workflow, at ->
        insert(:workorder,
          workflow: workflow,
          trigger: hd(workflow.triggers),
          dataclip: dataclip,
          state: :success,
          inserted_at: at,
          last_activity: at
        )
      end

      older_run = work_order.(older, ~U[2026-01-01 00:00:00.000000Z])
      newer_run = work_order.(newer, ~U[2026-01-02 00:00:00.000000Z])

      response =
        list(conn, project,
          search: "SYNC",
          sort: "-last_work_order.last_activity",
          include: "last_work_order"
        )

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/workflows?" <>
          "include=last_work_order&page=1&page_size=10&search=SYNC&sort=-last_work_order.last_activity"

      to_one = fn type, record ->
        %{"data" => %{"type" => type, "id" => record.id}}
      end

      record = fn workflow, run ->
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
          "relationships" => %{
            "project" => to_one.("projects", project),
            "last_work_order" => to_one.("work-orders", run)
          }
        }
      end

      included = fn workflow, run ->
        %{
          "type" => "work-orders",
          "id" => run.id,
          "attributes" => %{
            "state" => "success",
            "inserted_at" => DateTime.to_iso8601(run.inserted_at),
            "updated_at" => DateTime.to_iso8601(run.updated_at),
            "last_activity" => DateTime.to_iso8601(run.last_activity)
          },
          "relationships" => %{
            "workflow" => to_one.("workflows", workflow),
            "trigger" => to_one.("triggers", hd(workflow.triggers)),
            "dataclip" => to_one.("dataclips", dataclip)
          }
        }
      end

      assert response == %{
               "data" => [record.(newer, newer_run), record.(older, older_run)],
               "included" => [
                 included.(newer, newer_run),
                 included.(older, older_run)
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
  end

  describe "refusals" do
    test "a sort field it doesn't offer, an empty sort, a malformed - and two fields are each 400 at sort",
         %{conn: conn, project: project} do
      use =
        "use name or last_work_order.last_activity, with a leading - for descending"

      for {sort, detail} <- [
            {"updated_at", ~s(can't sort by "updated_at"; #{use})},
            {"", ~s(can't sort by ""; #{use})},
            {"-", ~s(can't sort by "-"; #{use})},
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

  defp get_url(conn, url) do
    %URI{path: path, query: query} = URI.parse(url)

    conn
    |> get("#{path}?#{query}")
    |> assert_spec_response(200)
  end

  defp ids(page), do: Enum.map(page["data"], & &1["id"])
end
