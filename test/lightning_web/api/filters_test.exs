defmodule LightningWeb.API.FiltersTest do
  use ExUnit.Case, async: true

  alias Lightning.Projects
  alias Lightning.Scope
  alias Lightning.Workflows
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Filters

  @person Scope.new(%Lightning.Accounts.User{})

  describe "runs/2" do
    test "answers the filters it accepts, parsed" do
      assert Filters.runs(
               %{
                 "inserted_before" => "2024-01-01T02:00:00+02:00",
                 "state" => "started,failed",
                 "page" => "2"
               },
               @person
             ) ==
               {:ok,
                %{
                  inserted_before: ~U[2024-01-01 00:00:00.000000Z],
                  state: ["started", "failed"]
                }}
    end
  end

  describe "datetime parameters" do
    test "a value that is not a datetime is refused, whatever it looks like" do
      for {filter, parameters} <- [
            {&Filters.runs/2,
             ~w(inserted_after inserted_before updated_after updated_before)},
            {&Filters.work_orders/2,
             ~w(inserted_after inserted_before updated_after updated_before)},
            {&Filters.log_lines/2, ~w(timestamp_after timestamp_before)}
          ],
          parameter <- parameters,
          value <- ["not-a-valid-datetime", "2024-13-45", "123456"] do
        assert {:error, changeset} = filter.(%{parameter => value}, @person)

        assert Errors.parameters(changeset).errors == [
                 %{parameter: parameter, code: :type, detail: "is invalid"}
               ],
               "#{parameter}=#{value}"
      end
    end
  end

  describe "runs/2 and work_orders/2 states" do
    test "a state that is not one of the resource's is refused" do
      for filter <- [&Filters.runs/2, &Filters.work_orders/2] do
        assert {:error, changeset} =
                 filter.(%{"state" => "started,bogus"}, @person)

        assert Errors.parameters(changeset).errors == [
                 %{
                   parameter: "state",
                   code: :not_allowed,
                   detail: "has an invalid entry"
                 }
               ]
      end
    end
  end

  describe "log_lines/2" do
    test "refuses a level that is not a log level" do
      assert {:error, changeset} =
               Filters.log_lines(%{"level" => "loud"}, @person)

      assert Errors.parameters(changeset).errors == [
               %{parameter: "level", code: :not_allowed, detail: "is invalid"}
             ]
    end
  end

  describe "project_id" do
    test "is required from the service account, after any other bad filter" do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      operator = Scope.new(account)

      required = %{
        parameter: "project_id",
        code: :required,
        detail: "can't be blank"
      }

      for {filter, bad} <- [
            {&Filters.runs/2, %{"state" => "bogus"}},
            {&Filters.work_orders/2, %{"state" => "bogus"}},
            {&Filters.log_lines/2, %{"level" => "loud"}}
          ] do
        assert {:error, changeset} = filter.(%{}, operator)
        assert Errors.parameters(changeset).errors == [required]

        assert {:error, changeset} = filter.(bad, operator)
        assert [_bad, ^required] = Errors.parameters(changeset).errors

        assert {:ok, _filters} =
                 filter.(%{"project_id" => Ecto.UUID.generate()}, operator)

        assert {:ok, _filters} = filter.(%{}, @person)
      end
    end
  end

  describe "work_orders/2" do
    test "refuses an id filter that isn't a UUID" do
      assert {:error, changeset} =
               Filters.work_orders(
                 %{
                   "id" => "#{Ecto.UUID.generate()},nope",
                   "workflow_id" => "nope"
                 },
                 @person
               )

      assert Enum.sort(Errors.parameters(changeset).errors) == [
               %{parameter: "id", code: :type, detail: "is invalid"},
               %{parameter: "workflow_id", code: :type, detail: "is invalid"}
             ]
    end
  end

  describe "collection_items/1" do
    test "counts an empty value as a value: an empty key stays, and an empty limit or cursor is refused" do
      Mox.stub(Lightning.MockConfig, :collections_default_stream_limit, fn ->
        25
      end)

      assert Filters.collection_items(%{"key" => ""}) ==
               {:ok, %{key: "", limit: 25}}

      for parameter <- ["limit", "cursor"] do
        assert {:error, changeset} =
                 Filters.collection_items(%{parameter => ""})

        assert Errors.parameters(changeset).errors == [
                 %{parameter: parameter, code: :type, detail: "is invalid"}
               ]
      end
    end
  end

  describe "projects/1" do
    test "at 2022-03-01, drops what it doesn't know and reads the rest, and ignores sort and search" do
      for {params, expected} <- [
            {%{"include" => "workflows,secrets,members,stats"},
             %{include: [:workflows, :members, :stats]}},
            {%{"include" => "secrets"}, %{}},
            {%{"include" => ["members", "Workflows"]}, %{include: [:members]}},
            {%{"include" => %{"a" => "b"}}, %{}},
            {%{"sort" => "-nope", "search" => %{"a" => "b"}, "page" => "2"}, %{}}
          ] do
        assert {:ok, %{filters: ^expected, params: list_params}} =
                 Filters.projects(dated(params, ~D[2022-03-01])),
               inspect(params)

        assert %Projects.ListParams{
                 search: nil,
                 sort_by: :name,
                 sort_direction: :asc
               } = list_params
      end
    end

    test "answers the relationships asked for, each once, and none for an empty list" do
      for {params, expected} <- [
            {%{}, []},
            {%{"include" => ""}, []},
            {%{"include" => "members"}, [:members]},
            {%{"include" => "stats"}, [:stats]},
            {%{"include" => "workflows,members,workflows"},
             [:workflows, :members]},
            {%{"include" => ["members", "workflows"]}, [:members, :workflows]}
          ] do
        assert {:ok, %{include: ^expected}} = Filters.projects(dated(params)),
               inspect(params)
      end
    end

    test "refuses the whole list when any value isn't a relationship, naming each one" do
      for {include, detail} <- [
            {"secrets",
             "can't include secrets; use workflows or members or stats"},
            {"workflows,secrets,stats,jobs",
             "can't include secrets, jobs; use workflows or members or stats"},
            {"Workflows",
             "can't include Workflows; use workflows or members or stats"},
            {Enum.map_join(1..7, ",", &"bad#{&1}"),
             "can't include bad1, bad2, bad3, bad4, bad5; use workflows or members or stats"},
            {String.duplicate("x", 3000),
             "can't include #{String.duplicate("x", 40)}; use workflows or members or stats"}
          ] do
        assert {:error, changeset} =
                 Filters.projects(dated(%{"include" => include}))

        assert Errors.parameters(changeset).errors == [
                 %{parameter: "include", code: :invalid_include, detail: detail}
               ],
               include
      end

      assert {:error, changeset} =
               Filters.projects(dated(%{"include" => %{"a" => "b"}}))

      assert Errors.parameters(changeset).errors == [
               %{parameter: "include", code: :type, detail: "is invalid"}
             ]
    end

    test "builds the ListParams from sort, search and the page, keeping sort and search as sent for the page links" do
      for {params, expected, links} <- [
            {%{}, %Projects.ListParams{}, %{}},
            {%{"sort" => "name"}, %Projects.ListParams{}, %{sort: "name"}},
            {%{"sort" => "-name"},
             %Projects.ListParams{sort_by: :name, sort_direction: :desc},
             %{sort: "-name"}},
            {%{"sort" => "stats.last_updated_at"},
             %Projects.ListParams{sort_by: :last_updated_at},
             %{sort: "stats.last_updated_at"}},
            {%{"sort" => "-stats.last_updated_at", "search" => " 50%_off "},
             %Projects.ListParams{
               sort_by: :last_updated_at,
               sort_direction: :desc,
               search: " 50%_off "
             }, %{sort: "-stats.last_updated_at", search: " 50%_off "}},
            {%{"search" => ""}, %Projects.ListParams{}, %{}},
            {%{"search" => "   "}, %Projects.ListParams{}, %{}},
            {%{"page" => "3abc", "page_size" => "abc"},
             %Projects.ListParams{page: 3}, %{}}
          ] do
        assert Filters.projects(dated(params)) ==
                 {:ok, %{params: expected, include: [], filters: links}},
               inspect(params)
      end
    end

    test "refuses a sort it doesn't offer or more than one field, quoting what was sent" do
      use = "use name or stats.last_updated_at, with a leading - for descending"

      for {sort, detail} <- [
            {"", ~s(can't sort by ""; #{use})},
            {"-", ~s(can't sort by "-"; #{use})},
            {"--name", ~s(can't sort by "--name"; #{use})},
            {"+name", ~s(can't sort by "+name"; #{use})},
            {"name-", ~s(can't sort by "name-"; #{use})},
            {" name", ~s(can't sort by " name"; #{use})},
            {"last_updated_at", ~s(can't sort by "last_updated_at"; #{use})},
            {"Name", ~s(can't sort by "Name"; #{use})},
            {String.duplicate("x", 3000),
             "can't sort by #{inspect(String.duplicate("x", 40))}; #{use}"},
            {"name,-stats.last_updated_at",
             "can sort by one field only; #{use}"},
            {"name,", "can sort by one field only; #{use}"},
            {"nope,nope", "can sort by one field only; #{use}"}
          ] do
        assert {:error, changeset} = Filters.projects(dated(%{"sort" => sort}))

        assert Errors.parameters(changeset).errors == [
                 %{parameter: "sort", code: :not_allowed, detail: detail}
               ],
               inspect(sort)
      end

      for {name, value} <- [{"sort", ["-name"]}, {"search", ["a"]}] do
        assert {:error, changeset} = Filters.projects(dated(%{name => value}))

        assert Errors.parameters(changeset).errors == [
                 %{parameter: name, code: :type, detail: "is invalid"}
               ]
      end
    end
  end

  describe "project/1" do
    test "reads include as projects/1 reads it, at each version, and ignores the list's other parameters" do
      for version <- [~D[2022-03-01], ~D[2026-12-01]],
          params <- [
            %{},
            %{"include" => ""},
            %{"include" => "workflows,members,stats,workflows"},
            %{"include" => "workflows,secrets"},
            %{"include" => ["members", "Workflows"]},
            %{"include" => %{"a" => "b"}}
          ] do
        conn = dated(params, version)

        expected =
          case Filters.projects(conn) do
            {:ok, %{include: include}} -> {:ok, include}
            {:error, changeset} -> {:error, Errors.parameters(changeset).errors}
          end

        actual =
          case Filters.project(conn) do
            {:ok, include} -> {:ok, include}
            {:error, changeset} -> {:error, Errors.parameters(changeset).errors}
          end

        assert actual == expected, inspect({version, params})
      end

      for version <- [~D[2022-03-01], ~D[2026-12-01]] do
        params = %{
          "id" => "x",
          "sort" => "-nope",
          "search" => %{},
          "page" => "x"
        }

        assert Filters.project(dated(params, version)) == {:ok, []}
      end
    end
  end

  describe "workflows/1" do
    test "offers its own sort fields" do
      assert {:ok, %{params: params}} =
               Filters.workflows(
                 dated(%{"sort" => "-last_work_order.last_activity"})
               )

      assert params == %Workflows.ListParams{
               sort_by: :last_activity,
               sort_direction: :desc
             }

      assert {:error, changeset} =
               Filters.workflows(dated(%{"sort" => "stats.last_updated_at"}))

      assert Errors.parameters(changeset).errors == [
               %{
                 parameter: "sort",
                 code: :not_allowed,
                 detail:
                   ~s(can't sort by "stats.last_updated_at"; use name or last_work_order.last_activity, with a leading - for descending)
               }
             ]
    end

    test "at 2022-03-01, reads nothing and asks for every workflow on one page" do
      assert Filters.workflows(
               dated(
                 %{"sort" => "-nope", "search" => "x", "page_size" => "2"},
                 ~D[2022-03-01]
               )
             ) ==
               {:ok,
                %{
                  params: %Workflows.ListParams{page_size: nil},
                  include: [:edges, :jobs, :triggers],
                  filters: %{}
                }}
    end
  end

  describe "page/1" do
    test "gives Repo.paginate/2 the page it would read from the request itself" do
      for params <- [
            %{"page" => "2", "page_size" => "50"},
            %{"page" => "5abc", "page_size" => "2.0"},
            %{"page" => "+3", "page_size" => " 4"},
            %{"page" => "0", "page_size" => "-1"},
            %{"page" => "", "page_size" => "abc"},
            %{"page" => ["2"], "page_size" => %{"a" => "2"}},
            %{"page" => "99999999999999999999", "page_size" => "1000"},
            %{"page" => 3, "page_size" => 0},
            %{"state" => "failed"}
          ] do
        assert scrivener(Filters.page(params)) == scrivener(params),
               inspect(params)
      end
    end

    test "answers the leading number, leaving out what it can't read" do
      assert Filters.page(%{"page" => "5abc", "page_size" => "2.0"}) ==
               [page: 5, page_size: 2]

      assert Filters.page(%{"page" => "abc", "page_size" => "0"}) == []
    end
  end

  defp scrivener(options) do
    config =
      Scrivener.Config.new(
        Lightning.Repo,
        Lightning.Repo.scrivener_defaults(),
        options
      )

    {config.page_number, config.page_size}
  end

  # A request as the API pipelines leave it, for `version`.
  defp dated(params, version \\ ~D[2026-12-01]),
    do: %Plug.Conn{params: params, private: %{api_version: version}}
end
