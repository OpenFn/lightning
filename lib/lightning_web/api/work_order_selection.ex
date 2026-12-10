defmodule LightningWeb.API.WorkOrderSelection do
  @moduledoc """
  Reads the body of a route that acts on many work orders at once: retries,
  cancellations and history exports.

  The body names the work orders by `filter`, the list endpoint's filters
  (`LightningWeb.API.Filters.work_orders/2`), or by `work_order_ids`, at most
  100 UUIDs, never both. A route may accept more keys, such as `job_id`.
  Every problem with the body is reported together, as entries for one 422
  `invalid`.
  """
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request

  @max_ids 100

  @type selection :: {:filter, map()} | {:ids, [Ecto.UUID.t()]}

  @doc """
  The selection and the body's other `extra` keys (UUIDs) from `conn`'s body.
  `ids?` says whether the route takes `work_order_ids`.
  """
  @spec read(Plug.Conn.t(), Lightning.Scope.t(), [atom()], keyword()) ::
          {:ok, selection(), map()} | {:error, term()}
  def read(conn, scope, extra, opts \\ []) do
    ids? = Keyword.get(opts, :ids?, true)
    accepted = [:filter] ++ if(ids?, do: [:work_order_ids], else: []) ++ extra

    with {:ok, key_entries} <- Request.check(conn, nil, accepted) do
      body = conn.body_params
      {selection, selection_entries} = selection(body, scope, ids?)
      {extras, extra_entries} = uuids(body, extra)

      case key_entries ++ selection_entries ++ extra_entries do
        [] -> {:ok, selection, extras}
        entries -> Errors.refuse(entries)
      end
    end
  end

  defp selection(%{"filter" => _, "work_order_ids" => _}, _scope, true),
    do:
      {nil,
       [
         Errors.entry(
           ["work_order_ids"],
           {"send filter or work_order_ids, not both", code: :exclusive}
         )
       ]}

  defp selection(%{"filter" => filter}, scope, _ids?) when is_map(filter) do
    # The route's project is the filter's project. The service account,
    # which would have to name one, is refused before the body is read.
    case Filters.work_orders(Map.delete(filter, "project_id"), scope) do
      {:ok, filters} ->
        {{:filter, filters}, []}

      {:error, changeset} ->
        {nil,
         Enum.map(Enum.reverse(changeset.errors), fn {field, error} ->
           Errors.entry(["filter", Atom.to_string(field)], error)
         end)}
    end
  end

  defp selection(%{"filter" => _not_an_object}, _scope, _ids?),
    do: {nil, [Errors.entry(["filter"], {"is not an object", code: :type})]}

  defp selection(%{"work_order_ids" => ids}, _scope, true) when is_list(ids) do
    bad =
      ids
      |> Enum.with_index()
      |> Enum.reject(fn {id, _index} -> match?({:ok, _}, Ecto.UUID.cast(id)) end)
      |> Enum.map(fn {_id, index} ->
        Errors.entry(["work_order_ids", index], {"is not a UUID", code: :type})
      end)

    too_many =
      if length(ids) > @max_ids,
        do: [
          Errors.entry(
            ["work_order_ids"],
            {"should have at most %{count} item(s)",
             count: @max_ids, code: :too_long}
          )
        ],
        else: []

    case bad ++ too_many do
      [] -> {{:ids, Enum.map(ids, &String.downcase/1)}, []}
      entries -> {nil, entries}
    end
  end

  defp selection(%{"work_order_ids" => _}, _scope, true),
    do:
      {nil,
       [
         Errors.entry(
           ["work_order_ids"],
           {"is not a list of UUIDs", code: :type}
         )
       ]}

  defp selection(_body, _scope, ids?),
    do:
      {nil,
       [
         Errors.entry(
           ["filter"],
           {if(ids?,
              do: "send filter or work_order_ids",
              else: "can't be blank"
            ), code: :required}
         )
       ]}

  defp uuids(body, keys) do
    Enum.reduce(keys, {%{}, []}, fn key, {values, entries} ->
      name = Atom.to_string(key)

      case Map.fetch(body, name) do
        :error ->
          {values, entries}

        {:ok, nil} ->
          {values, entries}

        {:ok, value} ->
          case Ecto.UUID.cast(value) do
            {:ok, uuid} ->
              {Map.put(values, key, uuid), entries}

            :error ->
              {values,
               entries ++ [Errors.entry([name], {"is not a UUID", code: :type})]}
          end
      end
    end)
  end
end
