defmodule LightningWeb.API.BulkSelection do
  @moduledoc """
  Reads the body of a route that acts on many work orders at once: either
  `filter`, the work order list route's filters, or `work_order_ids`, at most
  100 ids, never both. Every problem is an entry for one 422 `invalid`.
  """
  alias Lightning.Scope
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request

  @max_ids 100

  @doc """
  The selection the body names, as `Lightning.WorkOrders.list_for_bulk/2`
  takes it, and the entries for every problem with the body's other keys,
  `accepted` listing them. `required: false` lets the body name no
  selection, which then means every work order (an empty `filter`).
  """
  @spec read(Plug.Conn.t(), Scope.t(), [atom()], keyword()) ::
          {:ok, {:filter, map()} | {:ids, [Ecto.UUID.t()]} | nil,
           [Errors.entry()]}
          | {:error, LightningWeb.API.Problem.t()}
  def read(conn, scope, accepted, opts \\ []) do
    with {:ok, entries} <- Request.check(conn, nil, accepted) do
      body = conn.body_params
      required? = Keyword.get(opts, :required, true)

      {selection, selection_entries} =
        case {Map.fetch(body, "filter"), Map.fetch(body, "work_order_ids")} do
          {{:ok, _filter}, {:ok, _ids}} ->
            {nil,
             [
               Errors.entry(
                 [:work_order_ids],
                 {"send filter or work_order_ids, not both", code: :exclusive}
               )
             ]}

          {{:ok, filter}, :error} ->
            read_filter(filter, scope)

          {:error, {:ok, ids}} ->
            read_ids(ids)

          {:error, :error} when required? ->
            {nil,
             [
               Errors.entry(
                 [:filter],
                 {"send filter or work_order_ids", code: :required}
               )
             ]}

          {:error, :error} ->
            {{:filter, %{}}, []}
        end

      {:ok, selection, entries ++ selection_entries}
    end
  end

  defp read_filter(filter, scope) when is_map(filter) do
    case Filters.work_orders(Map.delete(filter, "project_id"), scope) do
      {:ok, filters} ->
        {{:filter, Map.delete(filters, :project_id)}, []}

      {:error, changeset} ->
        {nil, Errors.from_changeset(changeset, %{}, under: [:filter])}
    end
  end

  defp read_filter(_filter, _scope),
    do: {nil, [Errors.entry([:filter], {"must be an object", code: :type})]}

  defp read_ids(ids) when is_list(ids) and length(ids) > @max_ids do
    {nil,
     [
       Errors.entry(
         [:work_order_ids],
         {"should have at most %{count} item(s)",
          code: :too_long, count: @max_ids}
       )
     ]}
  end

  defp read_ids(ids) when is_list(ids) do
    ids
    |> Enum.with_index()
    |> Enum.reduce({[], []}, fn {id, index}, {good, bad} ->
      case Request.id({[:work_order_ids, index], id}) do
        {:ok, id} ->
          {[id | good], bad}

        {:error, _invalid} ->
          {good,
           [
             Errors.entry(
               [:work_order_ids, index],
               {"is not a UUID", code: :type}
             )
             | bad
           ]}
      end
    end)
    |> case do
      {good, []} -> {{:ids, Enum.reverse(good)}, []}
      {_good, bad} -> {nil, Enum.reverse(bad)}
    end
  end

  defp read_ids(_ids),
    do:
      {nil,
       [
         Errors.entry(
           [:work_order_ids],
           {"must be an array of UUIDs", code: :type}
         )
       ]}
end
