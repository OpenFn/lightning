defmodule LightningWeb.ExperimentChecks.Access.Access07Test do
  @moduledoc """
  ACCESS-07: User can log out.

  Spec: `DELETE /api/session`, account.md.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]

  # The password the user factory sets.
  @password "hello world!"

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  @tag story: "ACCESS-07", story_line: "story"
  test "ACCESS-07 story user logs out" do
    user = insert(:user)

    signed_in =
      build_conn()
      |> from_own_page()
      |> post(
        "/api/session",
        Jason.encode!(%{"email" => user.email, "password" => @password})
      )

    assert signed_in.status == 201

    session = signed_in |> follow() |> get("/api/session")
    assert session.status == 200

    assert %{"state" => "signed_in", "csrf_token" => csrf} =
             Jason.decode!(session.resp_body)["data"]

    out =
      session
      |> follow()
      |> put_req_header("x-csrf-token", csrf)
      |> delete("/api/session")

    assert out.status == 204
    assert out.resp_body == ""

    after_out = out |> follow() |> get("/api/session")
    assert after_out.status == 401
  end
end
