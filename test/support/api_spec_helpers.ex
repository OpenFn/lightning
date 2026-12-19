defmodule LightningWeb.API.SpecHelpers do
  @moduledoc """
  Assertions that API responses match the hand-written OpenAPI spec.

  Values are coerced, not checked strictly: `"1"` passes as an integer, and
  `format: uri` and `email` aren't checked.
  """
  import ExUnit.Assertions

  alias OpenApiSpex.Cast

  @spec_version ~D[2026-12-01]

  @doc """
  Asserts the response has `status` and its body matches what the spec says
  the request's route and method answer with that status and content type,
  and returns the body: decoded for a JSON type, such as `application/json`
  or `application/problem+json`, and otherwise the string sent, such as YAML.
  An empty body passes only where the spec gives the status no content, and
  returns `nil`.

  A request through a pipeline that reads `Lightning-API-Version` must be at
  the version the spec describes; a route that reads no version, such as the
  token endpoint, is checked whatever the request sent.
  """
  def assert_spec_response(%Plug.Conn{} = conn, status) do
    assert conn.status == status,
           "Expected status #{status}, got #{conn.status}: #{conn.resp_body}"

    version = conn.private[:api_version]

    assert version in [nil, @spec_version],
           "The spec describes only API version #{@spec_version}, but the " <>
             "request was for #{version}. Send `lightning-api-version: " <>
             "#{@spec_version}` (`@describetag api_version: \"#{@spec_version}\"`)."

    spec = spec()

    case conn.resp_body do
      "" -> assert_no_content(spec, conn)
      _body -> assert_body(spec, conn)
    end
  end

  defp assert_no_content(spec, conn) do
    response = response(spec, conn)

    assert response.content in [nil, %{}],
           "The spec's #{conn.status} response for #{conn.method} " <>
             "#{route(conn)} has a body, but the response was empty."

    nil
  end

  defp assert_body(spec, conn) do
    {media_type, schema} = response_schema(spec, conn)

    body =
      if String.ends_with?(media_type, "json"),
        do: Jason.decode!(conn.resp_body),
        else: conn.resp_body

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
    response = response(spec, conn)
    [content_type | _] = Plug.Conn.get_resp_header(conn, "content-type")
    media_type = content_type |> String.split(";") |> hd() |> String.trim()

    case response.content do
      %{^media_type => %{schema: schema}} ->
        {media_type, schema}

      content ->
        flunk(
          "The spec's #{conn.status} response for #{conn.method} " <>
            "#{route(conn)} has no #{media_type} body. It lists: " <>
            Enum.join(Map.keys(content || %{}), ", ")
        )
    end
  end

  defp response(spec, conn) do
    route = route(conn)

    operation =
      Enum.find_value(spec.paths, fn {path, item} ->
        path_shape(path) == path_shape(route) &&
          Map.get(item, conn.method |> String.downcase() |> String.to_atom())
      end) ||
        flunk("The spec has no operation for #{conn.method} #{route}.")

    case Map.get(operation.responses, Integer.to_string(conn.status)) do
      nil ->
        flunk(
          "The spec gives no #{conn.status} response for " <>
            "#{conn.method} #{route}."
        )

      %OpenApiSpex.Reference{"$ref": "#/components/responses/" <> name} ->
        Map.fetch!(spec.components.responses, name)

      response ->
        response
    end
  end

  defp route(conn) do
    %{route: route} =
      Phoenix.Router.route_info(
        LightningWeb.Router,
        conn.method,
        conn.request_path,
        conn.host
      )

    route
  end

  @doc """
  `path` with each parameter, `{name}` in the spec or `:name` in the router,
  replaced by `{}`, so the two compare whatever the parameters are called.
  """
  def path_shape(path), do: String.replace(path, ~r/\{\w+\}|:\w+/, "{}")

  @doc """
  The routes a version added, keyed by router verb and path, each with the
  date its spec operation gives in `x-added-in`. Raises for a marked operation
  the router doesn't have.
  """
  def added_routes do
    %{"paths" => paths} =
      YamlElixir.read_from_file!(LightningWeb.API.OpenApiController.path())

    routes = Phoenix.Router.routes(LightningWeb.Router)

    for {path, item} <- paths,
        {method, %{"x-added-in" => date}} <- item,
        into: %{} do
      verb = String.to_existing_atom(method)

      %{path: route_path} =
        Enum.find(
          routes,
          &(&1.verb == verb and path_shape(&1.path) == path_shape(path))
        ) ||
          raise "x-added-in on #{String.upcase(method)} #{path}, which the router doesn't have"

      {{verb, route_path}, Date.from_iso8601!(date)}
    end
  end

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
