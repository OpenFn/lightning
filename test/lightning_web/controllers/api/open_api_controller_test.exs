defmodule LightningWeb.API.OpenApiControllerTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SpecHelpers

  test "answers the spec as YAML to anyone, without a token", %{conn: conn} do
    conn = get(conn, ~p"/api/openapi.yaml")

    assert get_resp_header(conn, "content-type") == [
             "application/yaml; charset=utf-8"
           ]

    assert assert_spec_response(conn, 200) ==
             File.read!(LightningWeb.API.OpenApiController.path())
  end
end
