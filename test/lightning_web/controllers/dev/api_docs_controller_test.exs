defmodule LightningWeb.Dev.ApiDocsControllerTest do
  use ExUnit.Case, async: true

  test "the API viewer is routed only in development" do
    refute Enum.any?(
             Phoenix.Router.routes(LightningWeb.Router),
             &(&1.path == "/dev/api-docs")
           )
  end
end
