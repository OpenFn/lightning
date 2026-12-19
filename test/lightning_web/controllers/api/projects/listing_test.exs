defmodule LightningWeb.API.Projects.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "listing" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "page links carry the page size applied and no other query parameter",
         %{conn: conn, project: project} do
      insert(:workflow, project: project)

      page =
        conn
        |> get(~p"/api/projects?page=1&page_size=500&foo=bar")
        |> json_response(200)

      first =
        "#{LightningWeb.Endpoint.url()}/api/projects?page=1&page_size=100"

      assert page == %{
               "data" => [
                 %{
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
                   "links" => %{
                     "self" =>
                       "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}"
                   },
                   "relationships" => %{},
                   "type" => "projects"
                 }
               ],
               "included" => [],
               "meta" => %{
                 "total_entries" => 1,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 100
               },
               "links" => %{
                 "first" => first,
                 "self" => first,
                 "last" => first,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "ignores an include it doesn't know, as v2.20.1 did, and reads the rest",
         %{conn: conn, project: project} do
      workflow = insert(:workflow, project: project)

      page =
        conn
        |> get(~p"/api/projects?include=workflows,bogus")
        |> json_response(200)

      assert [%{"id" => id, "relationships" => relationships}] = page["data"]
      assert id == project.id

      assert relationships == %{
               "workflows" => %{
                 "data" => [%{"type" => "workflows", "id" => workflow.id}]
               }
             }

      assert [%{"type" => "workflows", "id" => included}] = page["included"]
      assert included == workflow.id
      assert page["links"]["self"] =~ "include=workflows"
      refute page["links"]["self"] =~ "bogus"
    end

    test "lists only the projects the token's user belongs to", %{conn: conn} do
      other_user = insert(:user)

      other_project =
        insert(:project, project_users: [%{user_id: other_user.id}])

      ids =
        conn
        |> assign_bearer(other_user)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [other_project.id]
    end

    test "lists only the projects a superuser belongs to", %{
      conn: conn,
      project: project
    } do
      superuser = insert(:user, role: :superuser)

      member_project =
        insert(:project, project_users: [%{user_id: superuser.id}])

      ids =
        conn
        |> assign_bearer(superuser)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [member_project.id]
      refute project.id in ids
    end
  end

  describe "listing, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "answers with the include asked for, and every link under /api/projects",
         %{conn: conn, user: user} do
      project =
        insert(:project,
          name: "alpha",
          project_users: [%{user: user, role: :owner}]
        )

      [membership] = project.project_users
      url = LightningWeb.Endpoint.url()
      page_url = "#{url}/api/projects?include=members&page=1&page_size=10"

      response =
        conn
        |> get(~p"/api/projects?include=members")
        |> assert_spec_response(200)

      assert response == %{
               "data" => [
                 %{
                   "type" => "projects",
                   "id" => project.id,
                   "attributes" => %{
                     "name" => "alpha",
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
                     "members" => %{
                       "data" => [
                         %{
                           "type" => "project-memberships",
                           "id" => membership.id
                         }
                       ]
                     }
                   },
                   "links" => %{"self" => "#{url}/api/projects/#{project.id}"}
                 }
               ],
               "included" => [
                 %{
                   "type" => "project-memberships",
                   "id" => membership.id,
                   "attributes" => %{"role" => "owner"},
                   "relationships" => %{
                     "project" => %{
                       "data" => %{"type" => "projects", "id" => project.id}
                     },
                     "user" => %{"data" => %{"type" => "users", "id" => user.id}}
                   }
                 },
                 %{
                   "type" => "users",
                   "id" => user.id,
                   "attributes" => %{
                     "first_name" => user.first_name,
                     "last_name" => user.last_name,
                     "email" => user.email
                   }
                 }
               ],
               "meta" => %{
                 "total_entries" => 1,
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

  describe "listing, for support staff, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "lists their own projects and every live, top-level one that allows support access, once each, by name, with includes and stats",
         %{conn: conn} do
      support = insert(:user, support_user: true)
      other = insert(:user)

      own =
        insert(:project,
          name: "alpha",
          allow_support_access: true,
          project_users: [%{user: support, role: :viewer}]
        )

      supported =
        insert(:project,
          name: "bravo",
          allow_support_access: true,
          project_users: [%{user: other, role: :owner}]
        )

      insert(:project, name: "charlie", project_users: [%{user: other}])

      insert(:project,
        name: "delta",
        allow_support_access: true,
        scheduled_deletion: DateTime.utc_now()
      )

      insert(:project,
        name: "echo",
        allow_support_access: true,
        parent: supported
      )

      [membership] = supported.project_users

      %{"data" => data, "included" => included} =
        conn
        |> assign_bearer(support)
        |> get(~p"/api/projects?include=members,stats")
        |> assert_spec_response(200)

      assert Enum.map(data, & &1["id"]) == [own.id, supported.id]

      assert List.last(data)["relationships"] == %{
               "members" => %{
                 "data" => [
                   %{"type" => "project-memberships", "id" => membership.id}
                 ]
               },
               "stats" => %{
                 "data" => %{"type" => "project-stats", "id" => supported.id}
               }
             }

      # Support access isn't a membership, so it isn't counted.
      assert %{"attributes" => %{"collaborators_count" => 1}} =
               Enum.find(
                 included,
                 &(&1["type"] == "project-stats" and &1["id"] == supported.id)
               )
    end

    test "a person who isn't support staff doesn't see a project that allows support access",
         %{conn: conn} do
      insert(:project, allow_support_access: true)

      assert %{"data" => []} =
               conn |> get(~p"/api/projects") |> assert_spec_response(200)
    end
  end

  describe "sorting, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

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

  describe "searching, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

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
  end

  describe "refusals, at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api]

    test "a sort field it doesn't offer and two fields are each 400 at sort",
         %{conn: conn} do
      use = "use name or stats.last_updated_at, with a leading - for descending"

      for {sort, detail} <- [
            {"updated_at", ~s(can't sort by "updated_at"; #{use})},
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

  describe "sorting and searching, at 2022-03-01" do
    @describetag api_version: "2022-03-01"
    setup [:assign_bearer_for_api]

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
