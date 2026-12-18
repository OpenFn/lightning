defmodule LightningWeb.Dev.ApiDocsControllerTest do
  use ExUnit.Case, async: true

  test "the API viewer isn't routed outside development" do
    refute Enum.any?(
             Phoenix.Router.routes(LightningWeb.Router),
             &(&1.path == "/dev/api-docs")
           )
  end
end
