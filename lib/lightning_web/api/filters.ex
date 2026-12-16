defmodule LightningWeb.API.Filters do
  @moduledoc """
  Reads a list route's query string into the typed values its context takes.

  A filter function answers `{:ok, filters}`, or `{:error, changeset}` with an
  error on every bad parameter, for
  `LightningWeb.API.Errors.refuse_parameters/1`.
  `page/1` never refuses.
  """
  import LightningWeb.API.Version, only: [sigil_V: 2]

  alias Ecto.Changeset
  alias Lightning.Config
  alias Lightning.Invocation.LogLine
  alias Lightning.Invocation.Query
  alias Lightning.Scope
  alias LightningWeb.API.Version

  defmodule Cursor do
    @moduledoc false
    # The id of the last item a page carried, base64 encoded.
    use Ecto.Type

    def type, do: :integer

    def cast(cursor) when is_binary(cursor) do
      with {:ok, decoded} <- Base.decode64(cursor),
           {id, ""} <- Integer.parse(decoded) do
        {:ok, id}
      else
        _invalid -> :error
      end
    end

    def cast(_cursor), do: :error

    def load(id), do: {:ok, id}
    def dump(id), do: {:ok, id}

    def encode(id), do: Base.encode64(to_string(id))
  end

  @collection_item_params %{
    created_after: :utc_datetime_usec,
    created_before: :utc_datetime_usec,
    cursor: Cursor,
    key: :string,
    limit: :integer,
    updated_after: :utc_datetime_usec,
    updated_before: :utc_datetime_usec
  }

  @collection_item_parameters Enum.map(
                                Map.keys(@collection_item_params),
                                &Atom.to_string/1
                              )

  @run_states Lightning.Run.states() |> Enum.map(&to_string/1)
  @work_order_states Lightning.WorkOrder.states() |> Enum.map(&to_string/1)
  @log_levels Ecto.Enum.dump_values(LogLine, :level)

  @doc """
  The run filters in `params`, or a changeset with an error on every bad
  parameter, none quoting its value.

  `state` is a comma-separated list of run states.
  """
  @spec runs(map(), Scope.t()) :: {:ok, map()} | {:error, Changeset.t()}
  def runs(params, scope) do
    params
    |> split_list("state")
    |> cast(
      Query.run_filter_types(),
      scope,
      &Changeset.validate_subset(&1, :state, @run_states)
    )
  end

  @doc """
  The work order filters in `params`, or a changeset with an error on every bad
  parameter, none quoting its value.

  `id` and `state` are comma-separated lists, `id` also a repeated parameter.
  """
  @spec work_orders(map(), Scope.t()) :: {:ok, map()} | {:error, Changeset.t()}
  def work_orders(params, scope) do
    params
    |> split_list("id")
    |> split_list("state")
    |> cast(
      Query.work_order_filter_types(),
      scope,
      &Changeset.validate_subset(&1, :state, @work_order_states)
    )
  end

  @doc """
  The log line filters in `params`, or a changeset with an error on every bad
  parameter, none quoting its value.
  """
  @spec log_lines(map(), Scope.t()) :: {:ok, map()} | {:error, Changeset.t()}
  def log_lines(params, scope) do
    cast(
      params,
      Query.log_line_filter_types(),
      scope,
      &Changeset.validate_inclusion(&1, :level, @log_levels)
    )
  end

  @doc """
  The collection item filters in `params`, or a changeset with an error on
  every bad parameter, none quoting its value.

  `limit` defaults to `Lightning.Config.collections_default_stream_limit/0`.
  An empty value is a value, not a missing one. `cursor` is the one the
  previous response carried. Parameters outside
  `collection_item_parameters/0` are left out.
  """
  @spec collection_items(map()) :: {:ok, map()} | {:error, Changeset.t()}
  def collection_items(params) do
    {%{limit: Config.collections_default_stream_limit()},
     @collection_item_params}
    |> Changeset.cast(params, Map.keys(@collection_item_params),
      empty_values: []
    )
    |> Changeset.validate_number(:limit, greater_than_or_equal_to: 0)
    |> Changeset.apply_action(:validate)
  end

  @doc "The names of the parameters `collection_items/1` reads."
  @spec collection_item_parameters() :: [String.t()]
  def collection_item_parameters, do: @collection_item_parameters

  @doc """
  The projects list's filters, or a changeset with an error on every bad
  parameter: `include`, a comma-separated list of `workflows`, `members` and
  `stats`.

  From `2026-12-01` any other `include` is a changeset error, as JSON:API has
  it. `2022-03-01` drops what it doesn't know and reads the rest, since
  `v2.20.1` ignored `include` and a client written for it may send anything.
  """
  @spec projects(Plug.Conn.t()) :: {:ok, map()} | {:error, Changeset.t()}
  def projects(%Plug.Conn{params: params} = conn) do
    allowed = [:workflows, :members, :stats]

    params =
      cond do
        Version.since?(conn, ~V[2026-12-01]) -> split_list(params, "include")
        Version.since?(conn, ~V[2022-03-01]) -> known_include(params, allowed)
      end

    {%{}, %{include: {:array, :string}}}
    |> Changeset.cast(params, [:include])
    |> validate_include(allowed)
    |> Changeset.apply_action(:validate)
  end

  defp known_include(params, allowed) do
    known = Enum.map(allowed, &Atom.to_string/1)

    case split_list(params, "include") do
      %{"include" => names} = params when is_list(names) ->
        Map.put(params, "include", Enum.filter(names, &(&1 in known)))

      params ->
        Map.delete(params, "include")
    end
  end

  @doc """
  A project's workflow list request, read as its API version reads it: the
  page to load, the records to include with each workflow, and the filters
  its page links carry. This is the one place the list's versions differ in
  what they read.

  From `2026-12-01` it reads `page` and `page_size` as `page/1` does, and
  `include`, a comma-separated list of `triggers`, `jobs`, `edges`,
  `jobs.project_credential`, `jobs.keychain_credential`, `stats` and
  `last_work_order`; anything else in `include` is a changeset error. A
  `jobs.` path includes `jobs` too, as JSON:API has it, so each included
  credential is named by a job. `2022-03-01` reads nothing: every workflow,
  with its jobs, triggers and edges. Each version is a branch of the `cond`,
  newest first; a version that reads the list differently adds one above.
  """
  @spec workflows(Plug.Conn.t()) ::
          {:ok, %{page: keyword() | :all, include: [atom()], filters: map()}}
          | {:error, Changeset.t()}
  def workflows(%Plug.Conn{params: params} = conn) do
    cond do
      Version.since?(conn, ~V[2026-12-01]) ->
        paged_workflows(params)

      Version.since?(conn, ~V[2022-03-01]) ->
        {:ok, %{page: :all, include: [:edges, :jobs, :triggers], filters: %{}}}
    end
  end

  defp paged_workflows(params) do
    with {:ok, filters} <-
           {%{}, %{include: {:array, :string}}}
           |> Changeset.cast(split_list(params, "include"), [:include])
           |> validate_include([
             :triggers,
             :jobs,
             :edges,
             :"jobs.project_credential",
             :"jobs.keychain_credential",
             :stats,
             :last_work_order
           ])
           |> Changeset.apply_action(:validate) do
      include = Map.get(filters, :include, [])

      {:ok,
       %{
         page: page(params),
         include: with_jobs(include),
         filters: filters
       }}
    end
  end

  defp with_jobs(include) do
    if :jobs not in include and
         Enum.any?(include, &String.starts_with?(Atom.to_string(&1), "jobs.")),
       do: [:jobs | include],
       else: include
  end

  # Unknown names are cut short, at most five, since they are the caller's own
  # text. An empty list is dropped, so page links don't carry `include=`.
  defp validate_include(changeset, allowed) do
    by_name = Map.new(allowed, &{Atom.to_string(&1), &1})

    case Changeset.get_change(changeset, :include) do
      nil ->
        changeset

      [] ->
        Changeset.delete_change(changeset, :include)

      names ->
        names = Enum.uniq(names)

        case Enum.reject(names, &is_map_key(by_name, &1)) do
          [] ->
            Changeset.put_change(
              changeset,
              :include,
              Enum.map(names, &by_name[&1])
            )

          unknown ->
            Changeset.add_error(
              changeset,
              :include,
              "can't include %{values}; use %{allowed}",
              code: :invalid_include,
              values:
                unknown
                |> Enum.take(5)
                |> Enum.map_join(", ", &String.slice(&1, 0, 40)),
              allowed: Enum.map_join(allowed, " or ", &Atom.to_string/1)
            )
        end
    end
  end

  @doc """
  The page `params` asks for, as `Lightning.Repo.paginate/2` takes it.

  Each value is read as Scrivener reads one: the number a string starts with,
  so `5abc` is 5 and `2.0` is 2. A value below 1, or one with no number to
  read, is left out and the default applies; it is never refused. Above 100,
  `page_size` is cut to 100 by the repo.
  """
  @spec page(map()) :: [page: pos_integer(), page_size: pos_integer()]
  def page(params) do
    for key <- [:page, :page_size],
        {:ok, number} <- [leading_number(params[Atom.to_string(key)])],
        do: {key, number}
  end

  defp leading_number(value) when is_binary(value),
    do: value |> Integer.parse() |> leading_number()

  defp leading_number({number, _rest}), do: leading_number(number)

  defp leading_number(number) when is_integer(number) and number > 0,
    do: {:ok, number}

  defp leading_number(_value), do: :error

  defp cast(params, types, scope, validate) do
    {%{}, types}
    |> Changeset.cast(params, Map.keys(types))
    |> validate.()
    |> require_operator_project(params, scope)
    |> Changeset.apply_action(:validate)
  end

  defp require_operator_project(changeset, params, scope) do
    if Scope.operator?(scope) and not Map.has_key?(params, "project_id"),
      do:
        Changeset.add_error(changeset, :project_id, "can't be blank",
          validation: :required
        ),
      else: changeset
  end

  defp split_list(params, key) do
    case params do
      %{^key => value} when is_binary(value) ->
        Map.put(params, key, String.split(value, ",", trim: true))

      _other ->
        params
    end
  end
end
