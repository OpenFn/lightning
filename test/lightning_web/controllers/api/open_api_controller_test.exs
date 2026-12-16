defmodule LightningWeb.API.OpenApiControllerTest do
  use LightningWeb.ConnCase, async: true

  test "answers the spec as YAML to anyone, without a token", %{conn: conn} do
    conn = get(conn, ~p"/api/openapi.yaml")

    assert conn.status == 200

    assert get_resp_header(conn, "content-type") == [
             "application/yaml; charset=utf-8"
           ]

    assert conn.resp_body ==
             File.read!(LightningWeb.API.OpenApiController.path())
  end
end
