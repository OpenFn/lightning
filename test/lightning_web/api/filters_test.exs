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
    test "reads no include on v2, whatever it says, as v2 never has" do
      for include <- ["members", "secrets", %{"a" => "b"}] do
        assert Filters.projects(%Plug.Conn{params: %{"include" => include}}) ==
                 {:ok, %{}}
      end
    end

    test "answers the relationships asked for, each once, and none for an empty list" do
      for {params, expected} <- [
            {%{}, %{}},
            {%{"include" => ""}, %{}},
            {%{"include" => "members"}, %{include: [:members]}},
            {%{"include" => "workflows,members,workflows"},
             %{include: [:workflows, :members]}},
            {%{"include" => ["members", "workflows"]},
             %{include: [:members, :workflows]}}
          ] do
        assert Filters.projects(v3(params)) == {:ok, expected},
               inspect(params)
      end
    end

    test "refuses the whole list when any value isn't a relationship, naming each one" do
      for {include, detail} <- [
            {"secrets", "can't include secrets; use workflows or members"},
            {"workflows,secrets,stats",
             "can't include secrets, stats; use workflows or members"},
            {"Workflows", "can't include Workflows; use workflows or members"},
            {Enum.map_join(1..7, ",", &"bad#{&1}"),
             "can't include bad1, bad2, bad3, bad4, bad5; use workflows or members"},
            {String.duplicate("x", 3000),
             "can't include #{String.duplicate("x", 40)}; use workflows or members"}
          ] do
        assert {:error, changeset} =
                 Filters.projects(v3(%{"include" => include}))

        assert Errors.parameters(changeset).errors == [
                 %{parameter: "include", code: :invalid_include, detail: detail}
               ],
               include
      end

      assert {:error, changeset} =
               Filters.projects(v3(%{"include" => %{"a" => "b"}}))

      assert Errors.parameters(changeset).errors == [
               %{parameter: "include", code: :type, detail: "is invalid"}
             ]
    end
  end

  describe "credentials_parent/1" do
    test "v2 reads project_id from the path or the query, v3 only from the path" do
      id = Ecto.UUID.generate()
      in_path = %{"project_id" => id}

      for {conn, expected} <- [
            {%Plug.Conn{params: %{}}, nil},
            {%Plug.Conn{params: in_path, query_params: in_path},
             {{:parameter, "project_id"}, id}},
            {%Plug.Conn{params: in_path, path_params: in_path},
             {{:path, "project_id"}, id}},
            {v3(%{}), nil},
            {%{v3(in_path) | query_params: in_path}, nil},
            {%{v3(in_path) | path_params: in_path}, {{:path, "project_id"}, id}}
          ] do
        assert Filters.credentials_parent(conn) == expected
      end
    end
  end

  describe "credentials/1 and credential/1" do
    test "v2 always includes the links, reads page and page_size, whatever include says, and shows no extra field" do
      for include <- ["owner", %{"a" => "b"}] do
        conn = %Plug.Conn{
          params: %{"include" => include, "page" => "2", "page_size" => "5"}
        }

        assert Filters.credentials(conn) ==
                 {:ok,
                  %{
                    page: [page: 2, page_size: 5],
                    include: [:project_credentials],
                    fields: [],
                    filters: %{}
                  }}

        assert Filters.credential(conn) ==
                 {:ok, %{include: [:project_credentials], fields: []}}
      end
    end

    test "v3 includes only what include names, page links carry it, and its view shows the OAuth client's name and the environments" do
      for {params, include, filters} <- [
            {%{}, [], %{}},
            {%{"include" => ""}, [], %{}},
            {%{"include" => "project_credentials,project_credentials"},
             [:project_credentials], %{include: [:project_credentials]}}
          ] do
        assert Filters.credentials(v3(params)) ==
                 {:ok,
                  %{
                    page: [],
                    include: include,
                    fields: [:oauth_client_name, :environments],
                    filters: filters
                  }},
               inspect(params)

        assert Filters.credential(v3(params)) ==
                 {:ok,
                  %{
                    include: include,
                    fields: [:oauth_client_name, :environments]
                  }},
               inspect(params)
      end
    end

    test "v3 refuses an include it doesn't offer" do
      for read <- [&Filters.credentials/1, &Filters.credential/1] do
        assert {:error, changeset} =
                 read.(v3(%{"include" => "project_credentials,projects"}))

        assert Errors.parameters(changeset).errors == [
                 %{
                   parameter: "include",
                   code: :invalid_include,
                   detail: "can't include projects; use project_credentials"
                 }
               ]
      end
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

  defp v3(params),
    do: %Plug.Conn{params: params, private: %{api_version: :v3}}
end
