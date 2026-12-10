defmodule LightningWeb.ExperimentChecks.Access.Access03Test do
  @moduledoc """
  ACCESS-03: User can confirm their email address.

  Spec: `PUT /api/confirmations/:token`, `POST /api/confirmations` and
  `GET /api/session` (`confirmation_required`), account.md.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers, only: [session_conn: 2]

  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserToken
  alias Lightning.Repo

  defp flags(overrides) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Map.get_lazy(overrides, flag, fn ->
        Lightning.Config.API.check_flag?(flag)
      end)
    end)
  end

  # The token an account confirmation email carries, stored as Lightning
  # stores the ones it emails.
  defp confirmation_token(user) do
    {token, changeset} = UserToken.build_email_token(user, "confirm", user.email)
    Repo.insert!(changeset)
    token
  end

  defp hours_ago(hours),
    do:
      DateTime.utc_now()
      |> DateTime.add(-hours * 3600)
      |> DateTime.truncate(:second)

  @tag story: "ACCESS-03", story_line: "story"
  test "ACCESS-03 story user confirms their email address" do
    user = insert(:user, confirmed_at: nil)
    token = confirmation_token(user)

    conn =
      build_conn() |> session_conn(user) |> put("/api/confirmations/#{token}")

    assert conn.status == 200

    assert Jason.decode!(conn.resp_body) == %{
             "data" => %{"confirmed" => "account"}
           }

    assert %User{confirmed_at: %DateTime{}} = Repo.reload(user)

    # Each token works once.
    again =
      build_conn() |> session_conn(user) |> put("/api/confirmations/#{token}")

    assert again.status == 404
    assert Jason.decode!(again.resp_body)["code"] == "not_found"
  end

  @tag story: "ACCESS-03", story_line: "req:1"
  test "ACCESS-03 req:1 where the instance requires it, unconfirmed accounts are locked out after a grace period" do
    flags(%{require_email_verification: true})

    late = insert(:user, confirmed_at: nil, inserted_at: hours_ago(49))
    fresh = insert(:user, confirmed_at: nil, inserted_at: hours_ago(1))

    # Past the grace period: locked out of every other route.
    session = build_conn() |> session_conn(late) |> get("/api/session")
    assert session.status == 200

    assert %{"state" => "confirmation_required"} =
             Jason.decode!(session.resp_body)["data"]

    me = build_conn() |> session_conn(late) |> get("/api/me")
    assert me.status == 401

    # ...but can still ask for the link again.
    resend = build_conn() |> session_conn(late) |> post("/api/confirmations")
    assert resend.status == 202

    # Within the grace period: not locked out.
    session = build_conn() |> session_conn(fresh) |> get("/api/session")
    assert session.status == 200
    assert %{"state" => "signed_in"} = Jason.decode!(session.resp_body)["data"]

    me = build_conn() |> session_conn(fresh) |> get("/api/me")
    assert me.status == 200
  end

  @tag story: "ACCESS-03", story_line: "req:2"
  test "ACCESS-03 req:2 resending the confirmation email is rate limited per account" do
    user = insert(:user, confirmed_at: nil)
    other = insert(:user, confirmed_at: nil)

    for _ <- 1..3 do
      conn = build_conn() |> session_conn(user) |> post("/api/confirmations")
      assert conn.status == 202
    end

    conn = build_conn() |> session_conn(user) |> post("/api/confirmations")
    assert conn.status == 429
    assert Jason.decode!(conn.resp_body)["code"] == "too_many_requests"

    # Another account has its own allowance.
    conn = build_conn() |> session_conn(other) |> post("/api/confirmations")
    assert conn.status == 202
  end
end
