defmodule LightningWeb.API.SpecHelpers do
  @moduledoc """
  Assertions that API responses match the hand-written OpenAPI spec.

  Values are coerced, not checked strictly: `"1"` passes as an integer, and
  `format: uri` and `email` aren't checked.

  Error bodies aren't checked: open_api_spex rejects valid `ProblemEntry` items.
  """
  import ExUnit.Assertions

  alias OpenApiSpex.Cast

  @spec_version ~D[2026-12-01]

  @doc """
  Asserts the response has `status` and its body matches what the spec says
  the request's route and method answer with that status, and returns the
  decoded body as `Phoenix.ConnTest.json_response/2` does.
  """
  def assert_spec_response(%Plug.Conn{} = conn, status) do
    body = Phoenix.ConnTest.json_response(conn, status)

    version = LightningWeb.API.Version.of(conn)

    assert version == @spec_version,
           "The spec describes only API version #{@spec_version}, but the " <>
             "request was for #{version}. Send `lightning-api-version: " <>
             "#{@spec_version}` (`@describetag api_version: \"#{@spec_version}\"`)."

    spec = spec()
    schema = response_schema(spec, conn)

    Cast.cast(%Cast{
      value: body,
      schema: OpenApiSpex.resolve_schema(schema, spec.components.schemas),
      schemas: spec.components.schemas,
      read_write_scope: :read
    })
    |> case do
      {:ok, _} ->
        body

      {:error, errors} ->
        flunk(
          "Response to #{conn.method} #{conn.request_path} doesn't match " <>
            "the spec:\n" <>
            Enum.map_join(
              errors,
              "\n",
              &"#{Cast.Error.message(&1)} at #{Cast.Error.path_to_string(&1)}"
            )
        )
    end
  end

  defp response_schema(spec, conn) do
    %{route: route} =
      Phoenix.Router.route_info(
        LightningWeb.Router,
        conn.method,
        conn.request_path,
        conn.host
      )

    operation =
      Enum.find_value(spec.paths, fn {path, item} ->
        path_shape(path) == path_shape(route) &&
          Map.get(item, conn.method |> String.downcase() |> String.to_atom())
      end) ||
        flunk("The spec has no operation for #{conn.method} #{route}.")

    response =
      Map.get(operation.responses, Integer.to_string(conn.status)) ||
        flunk(
          "The spec gives no #{conn.status} response for " <>
            "#{conn.method} #{route}."
        )

    [content_type | _] = Plug.Conn.get_resp_header(conn, "content-type")
    media_type = content_type |> String.split(";") |> hd() |> String.trim()

    case response.content do
      %{^media_type => %{schema: schema}} ->
        schema

      content ->
        flunk(
          "The spec's #{conn.status} response for #{conn.method} #{route} " <>
            "has no #{media_type} body. It lists: " <>
            Enum.join(Map.keys(content || %{}), ", ")
        )
    end
  end

  @doc """
  `path` with each parameter, `{name}` in the spec or `:name` in the router,
  replaced by `{}`, so the two compare whatever the parameters are called.
  """
  def path_shape(path), do: String.replace(path, ~r/\{\w+\}|:\w+/, "{}")

  @doc """
  The spec, decoded once per test run.
  """
  def spec do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        spec =
          LightningWeb.API.OpenApiController.path()
          |> YamlElixir.read_from_file!()
          |> OpenApiSpex.OpenApi.Decode.decode()

        :persistent_term.put(__MODULE__, spec)
        spec

      spec ->
        spec
    end
  end
end
