defmodule LightningWeb.API.RequestSchemasTest do
  @moduledoc """
  Holds each request schema in `LightningWeb.API.Requests` to the
  `requestBody` of the operation it names in `priv/openapi/lightning.yaml`,
  both ways, at every depth of the document's `data.attributes`: the same
  keys, the same required keys, closed objects, a nullable key exactly where
  one may be left out (the reader takes null as left out), and matching
  types, enum values and UUID pattern.
  """
  use ExUnit.Case, async: true

  alias LightningWeb.API.Request.Schema
  alias LightningWeb.API.Types

  @spec_doc YamlElixir.read_from_file!(LightningWeb.API.OpenApiController.path())

  defp request_schemas do
    {:ok, modules} = :application.get_key(:lightning, :modules)

    # The modules directly under Requests; the objects nested in them are
    # checked through their parent.
    for module <- modules,
        ["LightningWeb", "API", "Requests", _name] <-
          [String.split(inspect(module), ".")],
        do: module
  end

  defp operation(operation_id) do
    found =
      for {_path, item} <- @spec_doc["paths"],
          {_method, %{"operationId" => ^operation_id} = operation} <- item,
          do: operation

    case found do
      [operation] -> operation
      [] -> flunk("The spec has no operation #{operation_id}.")
    end
  end

  defp resolve(%{"$ref" => "#/components/schemas/" <> name}),
    do: Map.fetch!(@spec_doc["components"]["schemas"], name)

  defp resolve(schema), do: schema

  test "every request schema names its operation" do
    for module <- request_schemas() do
      Code.ensure_loaded!(module)

      assert function_exported?(module, :operation_id, 0),
             "#{inspect(module)} names no operation, so nothing holds it to the spec"
    end
  end

  test "each request schema reads what its operation's requestBody describes" do
    assert request_schemas() != []

    for module <- request_schemas() do
      operation = operation(module.operation_id())

      attributes =
        operation["requestBody"]["content"]["application/json"]["schema"]
        |> resolve()
        |> get_in(["properties", "data", "properties", "attributes"])
        |> resolve()

      assert_matches(module, attributes, "#{module.operation_id()} attributes")
    end
  end

  defp assert_matches(module, object, at) do
    assert object["type"] == "object", "#{at} isn't an object"

    assert object["additionalProperties"] == false,
           "#{at} isn't closed with additionalProperties: false"

    keys = Enum.map(Schema.keys(module), &Atom.to_string/1)
    properties = object["properties"] || %{}

    assert Enum.sort(Map.keys(properties)) == Enum.sort(keys),
           "#{at} lists other keys than #{inspect(module)} reads"

    required = required(module)

    assert Enum.sort(object["required"] || []) == Enum.sort(required),
           "#{at} requires other keys than #{inspect(module)} does"

    for key <- keys do
      property = resolve(properties[key])
      field = String.to_existing_atom(key)

      assert Map.get(property, "nullable", false) == key not in required,
             "#{at}.#{key}: nullable must be true exactly when the key may be " <>
               "left out, since null reads as left out"

      assert_type(module, field, property, "#{at}.#{key}")
    end
  end

  # What the schema's own changeset requires: the errors of an empty body.
  defp required(module) do
    %{errors: errors} = module.changeset(struct(module), %{})

    for {field, {_message, opts}} <- errors,
        opts[:validation] == :required,
        do: Atom.to_string(field)
  end

  defp assert_type(module, field, property, at) do
    case {module.__schema__(:embed, field), module.__schema__(:type, field)} do
      {%{cardinality: :one, related: related}, _type} ->
        assert_matches(related, property, at)

      {%{cardinality: :many, related: related}, _type} ->
        assert property["type"] == "array", "#{at} isn't an array"
        assert_matches(related, resolve(property["items"]), "#{at}[]")

      {nil, type} ->
        assert spec_type(type, property) == expected(type),
               "#{at} is #{inspect(spec_type(type, property))} in the spec, " <>
                 "#{inspect(expected(type))} in #{inspect(module)}"
    end
  end

  defp expected(Types.Boolean), do: %{"type" => "boolean"}
  defp expected(Types.Integer), do: %{"type" => "integer"}
  defp expected(:string), do: %{"type" => "string"}
  defp expected(:map), do: %{"type" => "object"}

  defp expected(Types.UUID),
    do: %{
      "type" => "string",
      "format" => "uuid",
      "pattern" => Types.UUID.pattern()
    }

  defp expected({:parameterized, {Ecto.Enum, %{on_dump: on_dump}}}),
    do: %{"type" => "string", "enum" => on_dump |> Map.values() |> Enum.sort()}

  defp spec_type({:parameterized, {Ecto.Enum, _params}}, property),
    do: %{
      "type" => property["type"],
      "enum" => Enum.sort(property["enum"] || [])
    }

  defp spec_type(Types.UUID, property),
    do: Map.take(property, ["type", "format", "pattern"])

  defp spec_type(_type, property), do: Map.take(property, ["type"])
end
