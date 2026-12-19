defmodule LightningWeb.API.RequestSpec.Build do
  @moduledoc false
  # What LightningWeb.API.RequestSpec does at compile time, kept apart so its
  # module body can call it.

  alias OpenApiSpex.Reference
  alias OpenApiSpex.Schema

  @doc "The JSON request body schema of `operation_id`, every `$ref` inlined."
  def request_body!(spec, operation_id) do
    operations =
      for {_path, item} <- spec.paths,
          operation <- [item.post, item.put, item.patch, item.delete],
          match?(%{operationId: ^operation_id}, operation),
          do: operation

    case operations do
      [%{requestBody: %{content: %{"application/json" => %{schema: schema}}}}] ->
        inline!(schema, spec.components.schemas)

      _none ->
        raise ArgumentError,
              "the OpenAPI spec has no JSON request body for #{operation_id}"
    end
  end

  defp inline!(%Reference{"$ref": ref} = reference, schemas) do
    case Reference.resolve_schema(reference, schemas) do
      nil -> raise ArgumentError, "the OpenAPI spec has no schema at #{ref}"
      schema -> inline!(schema, schemas)
    end
  end

  defp inline!(%Schema{} = schema, schemas) do
    each = &inline!(&1, schemas)

    %{
      schema
      | properties: map_values(schema.properties, each),
        items: each.(schema.items),
        additionalProperties: each.(schema.additionalProperties),
        allOf: list(schema.allOf, each),
        anyOf: list(schema.anyOf, each),
        oneOf: list(schema.oneOf, each)
    }
  end

  defp inline!(other, _schemas), do: other

  @doc """
  `schema` with nothing required and no key refused, at every depth, for the
  cast: OpenApiSpex stops an object's checks at its first unknown key, and at
  its missing required keys, so `LightningWeb.API.RequestSpec` checks those
  itself, every one, and leaves the cast the values.
  """
  def relax(%Schema{} = schema) do
    %{
      schema
      | required: nil,
        additionalProperties:
          if(schema.additionalProperties == false,
            do: nil,
            else: relax(schema.additionalProperties)
          ),
        properties: map_values(schema.properties, &relax/1),
        items: relax(schema.items),
        allOf: list(schema.allOf, &relax/1),
        anyOf: list(schema.anyOf, &relax/1),
        oneOf: list(schema.oneOf, &relax/1)
    }
  end

  def relax(other), do: other

  defp map_values(nil, _fun), do: nil

  defp map_values(map, fun),
    do: Map.new(map, fn {key, value} -> {key, fun.(value)} end)

  defp list(nil, _fun), do: nil
  defp list(schemas, fun), do: Enum.map(schemas, fun)
end

defmodule LightningWeb.API.RequestSpec do
  @moduledoc """
  Validates a request body against its operation's `requestBody` in
  `priv/openapi/lightning.yaml`, the spec for `2026-12-01`. The spec is the
  request schema: a body passes when the spec says it may be sent, and each
  thing wrong with it is an entry at the client's pointer.

  Validation only says yes or no. What the body means is the domain's
  changesets' to read, from the body as it was sent: OpenApiSpex's cast output
  is thrown away. It coerces as it checks, so `"true"` passes for a boolean and
  `"5"` for an integer, and the changesets read them the same way.

  The spec is read and every `$ref` in a validated body inlined at compile
  time, so a spec that doesn't parse, or names a schema it doesn't have, fails
  the build. Editing the file recompiles this module.

  OpenApiSpex stops checking an object at its first unknown key, and at its
  missing required keys, so this module finds those itself, all of them at
  every depth, and casts a copy of the schema with neither, which reports every
  other error. Each OpenApiSpex reason maps onto a code in
  `LightningWeb.API.Codes`; one with no mapping raises, and
  `request_spec_test.exs` fails for any the validated bodies could produce.
  """
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Request
  alias OpenApiSpex.Cast
  alias OpenApiSpex.Schema

  @path Path.expand("../../../priv/openapi/lightning.yaml", __DIR__)
  @external_resource @path

  # The operations whose bodies are validated against the spec. A route moves
  # onto the spec by adding its operation here and passing `spec:` to
  # `Request.document/3`.
  @operation_ids [
    "createProjectWorkflow",
    "putProjectWorkflowEnabled",
    "patchProjectWorkflow",
    "putProjectWorkflow",
    "updateMyProfile",
    "updateProject",
    "putProjectDataRetention",
    "putProjectSupportAccess",
    "putProject"
  ]

  # Every UUID a request sends, written in lower case, as Lightning stores it.
  @uuid_pattern "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

  spec =
    @path
    |> YamlElixir.read_from_file!()
    |> OpenApiSpex.OpenApi.Decode.decode()

  @bodies Map.new(@operation_ids, fn operation_id ->
            body =
              LightningWeb.API.RequestSpec.Build.request_body!(
                spec,
                operation_id
              )

            {operation_id,
             {body, LightningWeb.API.RequestSpec.Build.relax(body)}}
          end)

  @doc "The operations whose request bodies are validated against the spec."
  @spec operation_ids() :: [String.t()]
  def operation_ids, do: @operation_ids

  @doc """
  The request body schema of `operation_id`, every `$ref` inlined, as
  `validate/3` checks it.
  """
  @spec body_schema(String.t()) :: Schema.t()
  def body_schema(operation_id) do
    {schema, _relaxed} = Map.fetch!(@bodies, operation_id)
    schema
  end

  @doc """
  The entries for `value`, sent at `under` in the body of `operation_id`,
  checked against the part of the operation's request body schema at
  `under`: an `unknown_key` entry for each key a closed object doesn't have,
  a `required` entry for each required key missing or `null`, and one for each
  value of the wrong type, outside an enum, or not matching a format, a
  pattern, a length or a bound. Empty when the spec says it may be sent.
  """
  @spec validate(String.t(), term(), [Errors.segment()]) :: [Errors.entry()]
  def validate(operation_id, value, under) do
    {schema, relaxed} = Map.fetch!(@bodies, operation_id)

    structure(at(schema, under), value, under) ++
      cast(at(relaxed, under), value, under)
  end

  defp at(schema, path),
    do: Enum.reduce(path, schema, &Map.fetch!(&2.properties, &1))

  defp structure(%Schema{type: :object} = schema, value, path)
       when is_map(value) do
    properties = schema.properties || %{}

    unknown =
      if schema.additionalProperties == false,
        do: Request.unknown_keys(value, path, Map.keys(properties)),
        else: []

    missing =
      for key <- schema.required || [],
          not Map.has_key?(value, Atom.to_string(key)),
          do: Errors.entry(path ++ [key], {"can't be blank", code: :required})

    named =
      for {key, property} <- properties,
          {:ok, child} <- [Map.fetch(value, Atom.to_string(key))],
          entry <- structure(property, child, path ++ [key]),
          do: entry

    # A map keyed by the client, as positions is by id: each value is held to
    # the additionalProperties schema.
    named_keys =
      Enum.map(properties, fn {key, _property} -> Atom.to_string(key) end)

    keyed =
      for %Schema{} = values <- [schema.additionalProperties],
          {key, child} <- value,
          key not in named_keys,
          entry <- structure(values, child, path ++ [key]),
          do: entry

    unknown ++ missing ++ named ++ keyed
  end

  defp structure(%Schema{items: %Schema{} = items}, value, path)
       when is_list(value) do
    for {item, index} <- Enum.with_index(value),
        entry <- structure(items, item, path ++ [index]),
        do: entry
  end

  defp structure(_schema, _value, _path), do: []

  defp cast(schema, value, under) do
    case Cast.cast(schema, value, %{}) do
      {:ok, _cast} ->
        []

      {:error, errors} ->
        Enum.map(errors, &Errors.entry(under ++ &1.path, error(&1)))
    end
  end

  @doc """
  The OpenApiSpex reasons `validate/3` answers, each as an entry's code.
  Any other raises, since there is no fallback code.
  """
  @spec reasons() :: [atom()]
  def reasons,
    do: [
      :invalid_type,
      :null_value,
      :invalid_enum,
      :invalid_format,
      :max_length,
      :min_length,
      :minimum,
      :maximum,
      :max_items,
      :min_items
    ]

  defp error(%Cast.Error{reason: :invalid_type}), do: {"is invalid", code: :type}

  # A null where the spec allows none reads as left out, as Ecto reads nil.
  defp error(%Cast.Error{reason: :null_value}),
    do: {"can't be blank", code: :required}

  defp error(%Cast.Error{reason: :invalid_enum}),
    do: {"is invalid", code: :not_allowed}

  defp error(%Cast.Error{reason: :invalid_format, format: %Regex{} = regex} = e) do
    if Regex.source(regex) == @uuid_pattern,
      do: uuid_error(e.value),
      else: {"has invalid format", code: :format}
  end

  defp error(%Cast.Error{reason: :invalid_format}),
    do: {"has invalid format", code: :format}

  defp error(%Cast.Error{reason: :max_length, length: length}),
    do:
      {"should be at most %{count} character(s)", code: :too_long, count: length}

  defp error(%Cast.Error{reason: :min_length, length: length}),
    do:
      {"should be at least %{count} character(s)",
       code: :too_short, count: length}

  defp error(%Cast.Error{reason: :minimum, length: minimum}),
    do:
      {"must be greater than or equal to %{number}",
       code: :out_of_range, number: minimum}

  defp error(%Cast.Error{reason: :maximum, length: maximum}),
    do:
      {"must be less than or equal to %{number}",
       code: :out_of_range, number: maximum}

  defp error(%Cast.Error{reason: :max_items, length: length}),
    do: {"should have at most %{count} item(s)", code: :too_long, count: length}

  defp error(%Cast.Error{reason: :min_items, length: length}),
    do:
      {"should have at least %{count} item(s)", code: :too_short, count: length}

  defp error(%Cast.Error{reason: reason} = error) do
    raise ArgumentError,
          "OpenApiSpex refused a request with #{inspect(reason)} at " <>
            "#{inspect(error.path)}, which has no code: map it in " <>
            "LightningWeb.API.RequestSpec"
  end

  # A client matches the id it chose by string, so Lightning never lowers one.
  defp uuid_error(value) do
    if is_binary(value) and match?({:ok, _uuid}, Ecto.UUID.cast(value)) and
         byte_size(value) == 36,
       do: {"must be written in lower case", code: :format},
       else: {"is not a valid UUID", code: :format}
  end
end
