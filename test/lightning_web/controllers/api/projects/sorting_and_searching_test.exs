defmodule LightningWeb.API.Projects.SortingAndSearchingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "sorting" do
    setup %{user: user} do
      project = fn name, edited_at ->
        project = insert(:project, name: name, project_users: [%{user: user}])

        if edited_at,
          do: insert(:workflow, project: project, updated_at: edited_at)

        project
      end

      # Two projects tie on name and last edit, so only their ids order them.
      [first_alpha, second_alpha] =
        Enum.sort_by(
          [
            project.("alpha", ~U[2026-01-02 00:00:00Z]),
            project.("alpha", ~U[2026-01-02 00:00:00Z])
          ],
          & &1.id
        )

      beta = project.("beta", ~U[2026-01-03 00:00:00Z])
      gamma = project.("gamma", nil)

      # Its only workflow is deleted, so it has no last edit, like gamma.
      delta = project.("delta", nil)

      insert(:workflow,
        project: delta,
        updated_at: ~U[2026-01-09 00:00:00Z],
        deleted_at: ~U[2026-01-09 00:00:00Z]
      )

      [never_edited_first, never_edited_second] =
        Enum.sort_by([gamma, delta], & &1.id)

      %{
        first_alpha: first_alpha,
        second_alpha: second_alpha,
        beta: beta,
        gamma: gamma,
        delta: delta,
        never_edited: [never_edited_first, never_edited_second]
      }
    end

    test "orders by each field either way, ties by id, and projects never edited last",
         %{conn: conn} = context do
      %{first_alpha: a1, second_alpha: a2, beta: b, gamma: g, delta: d} =
        context

      never_edited = context.never_edited

      for {sort, expected} <- [
            {nil, [a1, a2, b, d, g]},
            {"name", [a1, a2, b, d, g]},
            {"-name", [g, d, b, a1, a2]},
            {"stats.last_updated_at", [a1, a2, b | never_edited]},
            {"-stats.last_updated_at", [b, a1, a2 | never_edited]}
          ] do
        query = if sort, do: [sort: sort], else: []

        assert ids(list(conn, query)) == Enum.map(expected, & &1.id),
               inspect(sort)
      end
    end

    test "holds across pages, whose links keep the sort and the search",
         %{conn: conn, user: user} = context do
      # Matches no search for "a", so it is left out.
      insert(:project, name: "zzz", project_users: [%{user: user}])

      first =
        list(conn,
          sort: "-stats.last_updated_at",
          search: "a",
          page_size: "2"
        )

      assert first["links"]["self"] ==
               "#{LightningWeb.Endpoint.url()}/api/projects?" <>
                 "page=1&page_size=2&search=a&sort=-stats.last_updated_at"

      pages =
        Stream.unfold(first, fn
          nil ->
            nil

          page ->
            {page, page["links"]["next"] && get_url(conn, page["links"]["next"])}
        end)
        |> Enum.to_list()

      assert length(pages) == 3

      assert Enum.flat_map(pages, &ids/1) ==
               Enum.map(
                 [context.beta, context.first_alpha, context.second_alpha] ++
                   context.never_edited,
                 & &1.id
               )
    end
  end

  describe "searching" do
    test "finds a name containing the text, whatever its case, on a page the unsearched list wouldn't reach",
         %{conn: conn, user: user} do
      for n <- 1..10,
          do: insert(:project, name: "aaa #{n}", project_users: [%{user: user}])

      named = fn name ->
        insert(:project, name: name, project_users: [%{user: user}])
      end

      clinic = named.("Zanzibar Clinic")
      percent = named.("50% Discount")
      underscore = named.("intake_v2")
      named.("500 Discount")
      named.("intakeXv2")

      for {search, expected} <- [
            {"CLINIC", [clinic]},
            {"50%", [percent]},
            {"_v2", [underscore]},
            {"e_v", [underscore]}
          ] do
        assert ids(list(conn, search: search)) == Enum.map(expected, & &1.id),
               search
      end
    end

    test "never finds a project the caller can't list", %{conn: conn, user: user} do
      mine = insert(:project, name: "clinic one", project_users: [%{user: user}])

      insert(:project,
        name: "clinic two",
        project_users: [%{user: insert(:user)}]
      )

      assert ids(list(conn, search: "clinic")) == [mine.id]
    end

    test "comes with a sort and an include", %{conn: conn, user: user} do
      older =
        insert(:project, name: "clinic a", project_users: [%{user: user}])

      newer =
        insert(:project, name: "clinic b", project_users: [%{user: user}])

      insert(:project, name: "other", project_users: [%{user: user}])
      edited_at = ~U[2026-01-02 00:00:00Z]

      insert(:workflow,
        project: older,
        updated_at: ~U[2026-01-01 00:00:00Z]
      )

      insert(:workflow, project: newer, updated_at: edited_at)

      response =
        list(conn,
          search: "CLINIC",
          sort: "-stats.last_updated_at",
          include: "stats"
        )

      url = LightningWeb.Endpoint.url()

      page_url =
        "#{url}/api/projects?include=stats&page=1&page_size=10&search=CLINIC&sort=-stats.last_updated_at"

      record = fn project ->
        %{
          "type" => "projects",
          "id" => project.id,
          "attributes" => %{
            "name" => project.name,
            "description" => nil,
            "env" => "main",
            "requires_mfa" => false,
            "retention_policy" => "retain_all",
            "inserted_at" => DateTime.to_iso8601(project.inserted_at),
            "updated_at" => DateTime.to_iso8601(project.updated_at)
          },
          "relationships" => %{
            "stats" => %{
              "data" => %{"type" => "project-stats", "id" => project.id}
            }
          },
          "links" => %{"self" => "#{url}/api/projects/#{project.id}"}
        }
      end

      stats = fn project, at ->
        %{
          "type" => "project-stats",
          "id" => project.id,
          "attributes" => %{
            "workflows_count" => 1,
            "collaborators_count" => 1,
            "last_updated_at" => DateTime.to_iso8601(at)
          }
        }
      end

      assert response == %{
               "data" => [record.(newer), record.(older)],
               "included" => [
                 stats.(newer, edited_at),
                 stats.(older, ~U[2026-01-01 00:00:00Z])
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
         %{conn: conn} do
      use = "use name or stats.last_updated_at, with a leading - for descending"

      for {sort, detail} <- [
            {"updated_at", ~s(can't sort by "updated_at"; #{use})},
            {"", ~s(can't sort by ""; #{use})},
            {"--name", ~s(can't sort by "--name"; #{use})},
            {"name,-stats.last_updated_at", "can sort by one field only; #{use}"}
          ] do
        conn = get(conn, ~p"/api/projects?#{[sort: sort]}")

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

    test "ignores sort and search, as v2.20.1 did, and its links carry neither",
         %{conn: conn, user: user} do
      projects =
        for name <- ~w(beta alpha),
            do: insert(:project, name: name, project_users: [%{user: user}])

      page =
        conn
        |> get(~p"/api/projects?#{[sort: "--bogus", search: "beta"]}")
        |> json_response(200)

      assert ids(page) ==
               projects |> Enum.sort_by(& &1.name) |> Enum.map(& &1.id)

      assert page["links"]["self"] ==
               "#{LightningWeb.Endpoint.url()}/api/projects?page=1&page_size=10"
    end
  end

  defp list(conn, query) do
    conn
    |> get(~p"/api/projects?#{query}")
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
