defmodule LightningWeb.API.Request.Schema do
  @moduledoc """
  Reads a request body into a request schema: an embedded schema in
  `LightningWeb.API.Requests` that says what one route's body may contain,
  at every depth, in the client's own keys.

  A request schema is the API's half of a write. It holds the keys the route
  takes, their JSON types (`LightningWeb.API.Types` for booleans, integers and
  ids, since Ecto's own casts take strings for them), the values an enum
  allows, and what the API requires. The context's changeset is the domain's
  half: names in use, the workflow graph, credentials, limits. It is built
  once, from what this reader returns, and handed to the write.

  Each request schema exports `changeset/2`, and `operation_id/0` naming its
  operation in the OpenAPI spec, which `LightningWeb.API.RequestSchemasTest`
  holds it to. A nested object is a module of its own, with its own
  `changeset/2`, embedded with `embeds_one` or `embeds_many`.
  """
  alias Ecto.Changeset
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Request

  @doc """
  Reads `params`, sent at `under` in the body, into `schema`.

  `data` fills the schema's virtual fields before the cast, for a rule that
  needs something the request sent elsewhere: a create's `data.id` goes in a
  virtual `id`, so a rule over the whole document can see it.

  Returns `{sent, entries}`. `entries` holds an `unknown_key` entry for each
  key the schema doesn't have, at any depth, a `type` entry for each item of
  a list that isn't an object, and one for each error of the schema's
  changeset, each pointing where the request sent it. `sent` is the
  values the request sent that cast, as a map with string keys at every
  depth, which is what context changesets take. A key sent as `null` is left
  out, as if it hadn't been sent, so a context's default applies.
  """
  @spec read(module(), map(), [Errors.segment()], map()) ::
          {map(), [Errors.entry()]}
  def read(schema, params, under, data \\ %{}) do
    changeset = schema.changeset(struct(schema, data), params)

    shape = shape_entries(schema, params, under)

    {sent(changeset),
     shape ++ placed(Errors.from_changeset(changeset, %{}, under: under), shape)}
  end

  # cast_embed refuses a list with an item that isn't an object at the list.
  # The item's own entry says where, so the list's goes.
  defp placed(entries, shape) do
    items = for %{code: :type, pointer: pointer} <- shape, do: pointer

    Enum.reject(entries, fn entry ->
      entry.code == :type and
        Enum.any?(items, &String.starts_with?(&1, entry[:pointer] <> "/"))
    end)
  end

  @doc """
  The fields a client may send to `schema`, as their keys: its fields and
  embeds, never its virtual fields, which the reader fills itself.
  """
  @spec keys(module()) :: [atom()]
  def keys(schema), do: schema.__schema__(:fields)

  defp shape_entries(schema, params, path) when is_map(params) do
    nested =
      for name <- schema.__schema__(:embeds),
          %{related: related, cardinality: cardinality} =
            schema.__schema__(:embed, name),
          entry <-
            nested_keys(
              cardinality,
              related,
              params[Atom.to_string(name)],
              path ++ [name]
            ),
          do: entry

    Request.unknown_keys(params, path, keys(schema)) ++ nested
  end

  # A value that isn't an object has no keys to check; the cast reports it.
  defp shape_entries(_schema, _params, _path), do: []

  defp nested_keys(:one, related, params, path),
    do: shape_entries(related, params, path)

  defp nested_keys(:many, related, items, path) when is_list(items) do
    for {item, index} <- Enum.with_index(items),
        entry <- item_entries(related, item, path ++ [index]),
        do: entry
  end

  defp nested_keys(:many, _related, _not_a_list, _path), do: []

  defp item_entries(related, item, path) when is_map(item),
    do: shape_entries(related, item, path)

  defp item_entries(_related, _item, path),
    do: [Errors.entry(path, {"is invalid", code: :type})]

  defp sent(%Changeset{changes: changes}) do
    Map.new(changes, fn
      {key, children} when is_list(children) ->
        {Atom.to_string(key), Enum.map(children, &sent/1)}

      {key, %Changeset{} = child} ->
        {Atom.to_string(key), sent(child)}

      {key, value} ->
        {Atom.to_string(key), value}
    end)
  end
end
