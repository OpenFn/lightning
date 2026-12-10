defmodule LightningWeb.API.Access.SigningUpTest do
  @moduledoc """
  ACCESS-01 (the first superuser) and ACCESS-02 (signing up): `POST /api/users`
  without a token, and what `GET /api/instance` says about it.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Config.API, as: ConfigAPI
  alias Lightning.Repo

  import Ecto.Query

  @password "a long enough password"

  defp flags(flags) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Keyword.get(flags, flag, ConfigAPI.check_flag?(flag))
    end)
  end

  defp body(extra \\ %{}) do
    Map.merge(
      %{
        "email" => "ada@example.com",
        "password" => @password,
        "first_name" => "Ada",
        "last_name" => "Lovelace"
      },
      extra
    )
  end

  defp sign_up(conn, body),
    do: post(conn, ~p"/api/users", Jason.encode!(body))

  defp instance(conn \\ build_conn()),
    do:
      conn |> get(~p"/api/instance") |> json_response(200) |> Map.fetch!("data")

  defp entries(conn) do
    conn
    |> assert_problem(422, :invalid)
    |> Map.get("errors", [])
    |> Enum.map(&{&1["pointer"], &1["code"]})
    |> Enum.sort()
  end

  defp assert_signed_in(conn, user) do
    conn = conn |> recycle() |> from_own_page() |> get(~p"/api/session")
    assert json_response(conn, 200)["data"]["user_id"] == user.id
  end

  describe "ACCESS-01 creating the first superuser on a new instance" do
    # A new instance: no superuser yet. The test database may hold seeded
    # ones, demoted here inside the test's transaction.
    setup do
      Repo.update_all(
        from(u in User, where: u.role == :superuser),
        set: [role: :user]
      )

      :ok
    end

    test "makes the superuser, signs them in, and setup is then done" do
      flags(allow_first_setup: true, allow_signup: false)
      refute Accounts.has_one_superuser?()
      assert %{"needs_setup" => true} = instance()

      conn = build_conn() |> from_own_page() |> sign_up(body())

      assert %{"data" => %{"id" => id, "attributes" => attributes}} =
               json_response(conn, 201)

      assert attributes["role"] == "superuser"
      assert attributes["email"] == "ada@example.com"
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert_signed_in(conn, Repo.get!(User, id))

      assert %{"needs_setup" => false} = instance()

      # The next sign-up, with sign-up off, is refused.
      build_conn()
      |> from_own_page()
      |> sign_up(body(%{"email" => "bob@example.com"}))
      |> assert_problem(401, :unauthenticated)
    end

    test "is refused when the instance has first setup turned off" do
      flags(allow_first_setup: false, allow_signup: false)

      assert %{"needs_setup" => false} = instance()

      build_conn()
      |> from_own_page()
      |> sign_up(body())
      |> assert_problem(401, :unauthenticated)

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "is not setup once a superuser exists, even with first setup on" do
      flags(allow_first_setup: true, allow_signup: true)
      insert(:user, role: :superuser)

      assert %{"needs_setup" => false} = instance()

      conn =
        build_conn()
        |> from_own_page()
        |> sign_up(body(%{"terms_accepted" => true}))

      assert json_response(conn, 201)["data"]["attributes"]["role"] == "user"
    end

    test "reports every problem with the body together" do
      flags(allow_first_setup: true)

      build_conn()
      |> from_own_page()
      |> sign_up(%{"email" => "nope", "password" => "short", "role" => "x"})
      |> assert_problem(422, :invalid)

      refute Accounts.has_one_superuser?()
    end
  end

  describe "ACCESS-02 signing up" do
    setup do
      insert(:user, role: :superuser)
      :ok
    end

    test "makes a user, signs them in and emails a confirmation link" do
      flags(allow_signup: true)
      assert %{"allow_signup" => true, "needs_setup" => false} = instance()

      conn =
        build_conn()
        |> from_own_page()
        |> sign_up(body(%{"terms_accepted" => true}))

      assert %{"data" => %{"id" => id, "attributes" => attributes}} =
               json_response(conn, 201)

      assert attributes["role"] == "user"
      user = Repo.get!(User, id)
      assert is_nil(user.confirmed_at)
      assert_signed_in(conn, user)

      assert_email_sent(fn email ->
        assert email.to == [{"Ada Lovelace", "ada@example.com"}] or
                 email.to == [{"", "ada@example.com"}] or
                 Enum.any?(email.to, fn {_name, address} ->
                   address == "ada@example.com"
                 end)

        assert email.subject =~ ~r/confirm/i
      end)
    end

    test "needs the terms accepted" do
      flags(allow_signup: true)

      build_conn()
      |> from_own_page()
      |> sign_up(body())
      |> entries()
      |> Kernel.==([{"#/terms_accepted", "required"}])
      |> assert()

      build_conn()
      |> from_own_page()
      |> sign_up(body(%{"terms_accepted" => false}))
      |> entries()
      |> Kernel.==([{"#/terms_accepted", "must_accept"}])
      |> assert()

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "refuses an email already taken, and any other key" do
      flags(allow_signup: true)
      insert(:user, email: "ada@example.com")

      conn =
        build_conn()
        |> from_own_page()
        |> sign_up(body(%{"terms_accepted" => true, "role" => "superuser"}))

      assert %{"errors" => errors} = json_response(conn, 422)

      assert Enum.sort(Enum.map(errors, &{&1["pointer"], &1["code"]})) == [
               {"#/email", "taken"},
               {"#/role", "unknown_key"}
             ]
    end

    test "instance.feature_off: sign-up is not offered" do
      flags(allow_signup: false)
      assert %{"allow_signup" => false} = instance()

      build_conn()
      |> from_own_page()
      |> sign_up(body(%{"terms_accepted" => true}))
      |> assert_problem(401, :unauthenticated)

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "is only open to Lightning's own pages" do
      flags(allow_signup: true)

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> sign_up(body(%{"terms_accepted" => true}))
      |> assert_problem(401, :unauthenticated)

      build_conn()
      |> session_conn(insert(:user), origin: :cross)
      |> sign_up(body(%{"terms_accepted" => true}))
      |> assert_problem(401, :unauthenticated)

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "a body that isn't an object is malformed" do
      flags(allow_signup: true)

      build_conn()
      |> from_own_page()
      |> post(~p"/api/users", "[1]")
      |> assert_problem(400, :malformed, [])
    end

    test "a signed-in person without the users grant is refused, not signed up" do
      flags(allow_signup: true)

      build_conn()
      |> session_conn(insert(:user))
      |> sign_up(body(%{"terms_accepted" => true}))
      |> assert_problem(403, :forbidden)
    end
  end
end
