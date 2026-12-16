defmodule LightningWeb.API.OpenApiRoutesTest do
  use ExUnit.Case, async: true

  import LightningWeb.API.SpecHelpers, only: [path_shape: 1]

  @methods ~w(get put post delete patch head options trace)

  defp spec_operations do
    %{"paths" => paths} =
      YamlElixir.read_from_file!(LightningWeb.API.OpenApiController.path())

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
    |> MapSet.new(
      &{&1.verb |> Atom.to_string() |> String.upcase(), path_shape(&1.path)}
    )
  end

  # One way only: the router keeps routes the spec doesn't describe.
  test "every operation in the OpenAPI spec has a route" do
    assert spec_operations()
           |> MapSet.difference(router_routes())
           |> Enum.sort() == []
  end
end
