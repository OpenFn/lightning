defmodule LightningWeb.API.OpenApiRoutesTest do
  use ExUnit.Case, async: true

  import LightningWeb.API.SpecHelpers, only: [path_shape: 1]

  alias Lightning.ServiceAccount.AccessToken
  alias LightningWeb.API.OpenApiController

  @methods ~w(get put post delete patch head options trace)

  defp spec_operations do
    %{"paths" => paths} =
      YamlElixir.read_from_file!(OpenApiController.path())

    for {path, item} <- paths,
        {method, _operation} <- item,
        method in @methods,
        into: MapSet.new() do
      {String.upcase(method), path_shape(path)}
    end
  end

  defp router_routes do
    LightningWeb.Router
    |> Phoenix.Router.routes()
    |> Enum.filter(&String.starts_with?(&1.path, "/api"))
    |> Enum.reject(&(&1.verb == :*))
    |> MapSet.new(
      &{&1.verb |> Atom.to_string() |> String.upcase(), path_shape(&1.path)}
    )
  end

  test "the OpenAPI spec describes every /api route in the router, and no other" do
    spec = spec_operations()
    routed = router_routes()

    assert routed |> MapSet.difference(spec) |> Enum.sort() == [],
           "routes the spec doesn't describe"

    assert spec |> MapSet.difference(routed) |> Enum.sort() == [],
           "operations in the spec that the router doesn't have"
  end

  test "every operation names the credentials it takes" do
    %{"paths" => paths} =
      YamlElixir.read_from_file!(OpenApiController.path())

    missing =
      for {path, item} <- paths,
          {method, operation} <- item,
          method in @methods,
          not Map.has_key?(operation, "security"),
          do: "#{String.upcase(method)} #{path}"

    assert missing == [],
           "operations without security, which the spec would read as " <>
             "taking no sign-in"
  end

  test "the service account's scopes are its token grants" do
    %{"components" => %{"securitySchemes" => %{"serviceAccount" => scheme}}} =
      YamlElixir.read_from_file!(OpenApiController.path())

    assert scheme["flows"]["clientCredentials"]["scopes"]
           |> Map.keys()
           |> Enum.sort() == Enum.sort(AccessToken.scopes())
  end
end
