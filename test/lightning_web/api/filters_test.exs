defmodule LightningWeb.API.FiltersTest do
  use ExUnit.Case, async: true

  alias Lightning.Scope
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
            {%{"sort" => "-nope", "search" => %{"a" => "b"}}, %{}}
          ] do
        assert {:ok, %{filters: ^expected, sort: [], search: nil}} =
                 Filters.projects(dated(params, ~D[2022-03-01])),
               inspect(params)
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

    test "answers the sort asked for as the context takes it, keeping it as sent for the page links" do
      for {sort, expected} <- [
            {"name", [asc: :name]},
            {"-name", [desc: :name]},
            {"stats.last_updated_at", [asc: :last_updated_at]},
            {"-stats.last_updated_at,name",
             [desc: :last_updated_at, asc: :name]},
            {["-name"], [desc: :name]}
          ] do
        assert {:ok, %{sort: ^expected, filters: %{sort: sent}}} =
                 Filters.projects(dated(%{"sort" => sort}))

        assert Enum.join(List.wrap(sent), ",") == Enum.join(List.wrap(sort), ","),
               inspect(sort)
      end

      assert {:ok, %{sort: [], filters: filters}} = Filters.projects(dated(%{}))
      refute Map.has_key?(filters, :sort)
    end

    test "refuses a sort with any field it doesn't offer, naming each one" do
      use = "use name or stats.last_updated_at, with a leading - for descending"

      for {sort, values} <- [
            {"", ~s("")},
            {"name,", ~s("")},
            {"-", ~s("-")},
            {"--name", ~s("--name")},
            {"+name", ~s("+name")},
            {"name-", ~s("name-")},
            {" name", ~s(" name")},
            {"Name,last_updated_at,stats.last_updated_at",
             ~s("Name", "last_updated_at")},
            {Enum.map_join(1..7, ",", &"bad#{&1}"),
             ~s("bad1", "bad2", "bad3", "bad4", "bad5")},
            {String.duplicate("x", 3000), inspect(String.duplicate("x", 40))}
          ] do
        assert {:error, changeset} = Filters.projects(dated(%{"sort" => sort}))

        assert Errors.parameters(changeset).errors == [
                 %{
                   parameter: "sort",
                   code: :not_allowed,
                   detail: "can't sort by #{values}; #{use}"
                 }
               ],
               inspect(sort)
      end

      assert {:error, changeset} =
               Filters.projects(dated(%{"sort" => %{"a" => "b"}}))

      assert Errors.parameters(changeset).errors == [
               %{parameter: "sort", code: :type, detail: "is invalid"}
             ]
    end

    test "reads search as sent, and none for an empty or blank one" do
      for {search, expected} <- [
            {"Clinic", "Clinic"},
            {" 50%_off ", " 50%_off "},
            {"", nil},
            {"   ", nil}
          ] do
        assert {:ok, %{search: ^expected}} =
                 Filters.projects(dated(%{"search" => search})),
               inspect(search)
      end

      assert {:error, changeset} =
               Filters.projects(dated(%{"search" => ["a"]}))

      assert Errors.parameters(changeset).errors == [
               %{parameter: "search", code: :type, detail: "is invalid"}
             ]
    end
  end

  describe "workflows/1" do
    test "offers its own sort fields" do
      assert {:ok, %{sort: [desc: :last_activity, asc: :name]}} =
               Filters.workflows(
                 dated(%{"sort" => "-last_work_order.last_activity,name"})
               )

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

    test "at 2022-03-01, reads nothing" do
      assert Filters.workflows(
               dated(%{"sort" => "-nope", "search" => "x"}, ~D[2022-03-01])
             ) ==
               {:ok,
                %{
                  page: :all,
                  include: [:edges, :jobs, :triggers],
                  sort: [],
                  search: nil,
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
