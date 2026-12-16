defmodule LightningWeb.API.SpecHelpers do
  @moduledoc """
  Assertions that API responses match the hand-written OpenAPI spec.
  """

  @doc """
  Asserts the decoded JSON `json` conforms to the spec's component schema
  `schema_name`, and returns `json`.
  """
  def assert_matches_spec(json, schema_name) do
    OpenApiSpex.TestAssertions.assert_schema(json, schema_name, spec())
    json
  end

  @doc """
  The spec, decoded once per test run.
  """
  def spec do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        spec =
          Application.app_dir(:lightning, "priv/openapi/lightning.yaml")
          |> YamlElixir.read_from_file!()
          |> OpenApiSpex.OpenApi.Decode.decode()

        :persistent_term.put(__MODULE__, spec)
        spec

      spec ->
        spec
    end
  end
end
