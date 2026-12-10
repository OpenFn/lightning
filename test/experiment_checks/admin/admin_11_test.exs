Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin11Test do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.ExperimentChecks.Admin.Helpers

  alias Lightning.Auditing.Audit
  alias Lightning.Repo

  # ADMIN-11: Service account can exchange its assertion for an access token.
  # POST /api/oauth/token, the client credentials grant with private_key_jwt.

  defp bearer(conn, token),
    do:
      conn
      |> json()
      |> put_req_header("authorization", "Bearer " <> token)

  @tag story: "ADMIN-11", story_line: "story"
  test "ADMIN-11 story the service account trades a signed assertion for an access token" do
    sa = register_service_account()

    resp = request_token(sa, ["users:read"])

    assert %{
             "access_token" => token,
             "token_type" => "Bearer",
             "expires_in" => 300,
             "scope" => "users:read"
           } = json_response(resp, 200)

    assert get_resp_header(resp, "cache-control") |> Enum.join(",") =~
             "no-store"

    used = build_conn() |> bearer(token) |> get("/api/users")
    assert used.status == 200
  end

  @tag story: "ADMIN-11", story_line: "req:1"
  test "ADMIN-11 req:1 the token carries only the grants requested" do
    sa = register_service_account()

    resp = request_token(sa, ["users:read"])

    assert %{"access_token" => token, "scope" => scope} =
             json_response(resp, 200)

    assert String.split(scope, " ") == ["users:read"]

    allowed = build_conn() |> bearer(token) |> get("/api/users")
    assert allowed.status == 200

    refused = build_conn() |> bearer(token) |> get("/api/projects")
    assert refused.status == 403
    assert code(refused) == "insufficient_scope"
    assert body(refused)["scope"] == "projects:write"
  end

  @tag story: "ADMIN-11", story_line: "req:2"
  test "ADMIN-11 req:2 issuing a token is audited" do
    sa = register_service_account()

    resp = request_token(sa, ["users:read", "projects:write"])
    assert json_response(resp, 200)

    assert [event] =
             from(a in Audit, where: a.event == "token_issued") |> Repo.all()

    assert event.actor_type == :service_account
    recorded = inspect({event.metadata, event.changes})
    assert recorded =~ "users:read"
    assert recorded =~ "projects:write"
  end
end
