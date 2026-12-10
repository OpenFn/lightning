defmodule LightningWeb.ExperimentChecks.Access.Access01Test do
  @moduledoc """
  ACCESS-01: Visitor can create the first superuser account on a new instance.

  Spec: `GET /api/instance` (`needs_setup`) and `POST /api/users` without a
  token (users.md, planned additional scope of Create a user).
  """
  use LightningWeb.ConnCase, async: true

  # A new instance: ConnCase would otherwise make a superuser first.
  @moduletag create_initial_user: false

  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Accounts.User
  alias Lightning.Repo

  @password "a long enough password"

  defp flags(overrides) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Map.get_lazy(overrides, flag, fn ->
        Lightning.Config.API.check_flag?(flag)
      end)
    end)
  end

  defp signup_body(email) do
    Jason.encode!(%{
      "email" => email,
      "password" => @password,
      "first_name" => "Ada",
      "last_name" => "Lovelace",
      "terms_accepted" => true
    })
  end

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  defp instance(conn) do
    conn = conn |> from_own_page() |> get("/api/instance")
    assert conn.status == 200
    Jason.decode!(conn.resp_body)["data"]
  end

  defp assert_code(conn, status, code) do
    assert conn.status == status
    assert Jason.decode!(conn.resp_body)["code"] == code
  end

  @tag story: "ACCESS-01", story_line: "story"
  test "ACCESS-01 story visitor creates the first superuser on a new instance and is signed in",
       %{conn: conn} do
    flags(%{allow_first_setup: true, allow_signup: true})
    refute Repo.exists?(User)

    assert %{"needs_setup" => true} = instance(build_conn())

    conn =
      conn
      |> from_own_page()
      |> post("/api/users", signup_body("first-admin@example.com"))

    assert conn.status == 201
    body = Jason.decode!(conn.resp_body)
    assert %{"id" => id, "attributes" => attrs} = body["data"]
    assert attrs["email"] == "first-admin@example.com"
    assert attrs["role"] == "superuser"

    assert %User{role: :superuser} = Repo.get(User, id)

    session = conn |> follow() |> get("/api/session")
    assert session.status == 200

    assert %{"state" => "signed_in", "user_id" => ^id} =
             Jason.decode!(session.resp_body)["data"]

    assert %{"needs_setup" => false} = instance(build_conn())
  end

  @tag story: "ACCESS-01", story_line: "scen:instance.feature_off"
  test "ACCESS-01 scen:instance.feature_off the setup page is blocked", %{
    conn: conn
  } do
    flags(%{allow_first_setup: false, allow_signup: false})
    refute Repo.exists?(User)

    assert %{"needs_setup" => false} = instance(build_conn())

    conn =
      conn
      |> from_own_page()
      |> post("/api/users", signup_body("first-admin@example.com"))

    assert_code(conn, 401, "unauthenticated")
    refute Repo.exists?(User)
  end

  @tag story: "ACCESS-01", story_line: "cross:auth.missing_grant"
  test "ACCESS-01 cross:auth.missing_grant a service account token without users:write can't create the first superuser",
       %{conn: conn} do
    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> with_service_account(["users:read"])

    refute Repo.exists?(User)

    conn =
      post(
        conn,
        "/api/users",
        Jason.encode!(%{
          "email" => "first-admin@example.com",
          "password" => @password,
          "first_name" => "Ada",
          "last_name" => "Lovelace",
          "role" => "superuser"
        })
      )

    assert_code(conn, 403, "insufficient_scope")
    assert Jason.decode!(conn.resp_body)["scope"] == "users:write"

    assert get_resp_header(conn, "www-authenticate") == [
             ~s(Bearer error="insufficient_scope", scope="users:write")
           ]

    refute Repo.exists?(User)
  end
end
