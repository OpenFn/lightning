defmodule LightningWeb.ExperimentChecks.Access.Access02Test do
  @moduledoc """
  ACCESS-02: Visitor can sign up for an account.

  Spec: `POST /api/users` without a token (users.md, planned additional scope
  of Create a user) and `GET /api/instance` (`allow_signup`).
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.SessionHelpers, only: [from_own_page: 1]
  import Swoosh.TestAssertions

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
      "first_name" => "Grace",
      "last_name" => "Hopper",
      "terms_accepted" => true
    })
  end

  defp follow(conn), do: conn |> recycle() |> from_own_page()

  setup do
    # Not a new instance: first setup is done, so sign-up makes a plain user.
    insert(:user, role: :superuser)
    :ok
  end

  @tag story: "ACCESS-02", story_line: "story"
  test "ACCESS-02 story visitor signs up for an account", %{conn: conn} do
    flags(%{allow_signup: true})

    conn =
      conn
      |> from_own_page()
      |> post("/api/users", signup_body("grace@example.com"))

    assert conn.status == 201

    assert %{"id" => id, "attributes" => attrs} =
             Jason.decode!(conn.resp_body)["data"]

    assert attrs["email"] == "grace@example.com"
    assert attrs["role"] == "user"
    assert attrs["first_name"] == "Grace"
    assert attrs["last_name"] == "Hopper"

    assert %User{email: "grace@example.com", role: :user} = Repo.get(User, id)
  end

  @tag story: "ACCESS-02", story_line: "req:1"
  test "ACCESS-02 req:1 new user is logged in and sent a confirmation email",
       %{conn: conn} do
    flags(%{allow_signup: true})

    conn =
      conn
      |> from_own_page()
      |> post("/api/users", signup_body("grace@example.com"))

    assert conn.status == 201
    id = Jason.decode!(conn.resp_body)["data"]["id"]

    session = conn |> follow() |> get("/api/session")
    assert session.status == 200

    assert %{"state" => "signed_in", "user_id" => ^id} =
             Jason.decode!(session.resp_body)["data"]

    assert_email_sent(fn email ->
      Enum.any?(email.to, fn {_name, address} ->
        address == "grace@example.com"
      end)
    end)

    assert %User{confirmed_at: nil} = Repo.get(User, id)
  end

  @tag story: "ACCESS-02", story_line: "scen:instance.feature_off"
  test "ACCESS-02 scen:instance.feature_off signup is not offered", %{
    conn: conn
  } do
    flags(%{allow_signup: false})

    instance = build_conn() |> from_own_page() |> get("/api/instance")
    assert instance.status == 200
    assert %{"allow_signup" => false} = Jason.decode!(instance.resp_body)["data"]

    conn =
      conn
      |> from_own_page()
      |> post("/api/users", signup_body("grace@example.com"))

    assert conn.status == 401
    assert Jason.decode!(conn.resp_body)["code"] == "unauthenticated"
    refute Repo.get_by(User, email: "grace@example.com")
    assert_no_email_sent()
  end
end
