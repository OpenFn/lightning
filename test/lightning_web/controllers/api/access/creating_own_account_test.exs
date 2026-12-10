defmodule LightningWeb.API.Access.CreatingOwnAccountTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Config.API, as: ConfigAPI

  @password "a long enough password"
  @bearer ["Bearer"]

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

  defp create_account(conn, body),
    do: post(conn, ~p"/api/users", Jason.encode!(body))

  # The next request from the same browser, with the cookie the answer set.
  defp session_of(conn) do
    conn |> recycle() |> from_own_page() |> get(~p"/api/session")
  end

  defp assert_created(conn, role) do
    body = json_response(conn, 201)
    user = Accounts.get_user_by_email("ada@example.com")

    assert body == %{
             "data" => %{
               "type" => "users",
               "id" => user.id,
               "attributes" => %{
                 "email" => "ada@example.com",
                 "first_name" => "Ada",
                 "last_name" => "Lovelace",
                 "role" => role
               },
               "links" => %{"self" => url(~p"/api/users/#{user.id}")}
             }
           }

    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert json_response(session_of(conn), 200)["data"]["user_id"] == user.id
    user
  end

  describe "first setup" do
    @describetag create_initial_user: false
    test "a visitor on an instance with no superuser becomes the superuser and is signed in" do
      flags(allow_first_setup: true, allow_signup: false)

      conn = build_conn() |> from_own_page() |> create_account(body())

      user = assert_created(conn, "superuser")
      assert user.role == :superuser
    end

    test "is blocked when the instance doesn't allow first setup" do
      flags(allow_first_setup: false, allow_signup: false)

      build_conn()
      |> from_own_page()
      |> create_account(body())
      |> assert_unauthenticated(:unauthenticated, @bearer)

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "is over once the instance has a superuser" do
      flags(allow_first_setup: true, allow_signup: false)
      insert(:user, role: :superuser)

      build_conn()
      |> from_own_page()
      |> create_account(body())
      |> assert_unauthenticated(:unauthenticated, @bearer)
    end
  end

  describe "signing up" do
    test "makes a user, signs them in and emails a confirmation link" do
      flags(allow_signup: true)

      conn =
        build_conn()
        |> from_own_page()
        |> create_account(body(%{"terms_accepted" => true}))

      user = assert_created(conn, "user")
      assert user.role == :user
      assert user.confirmed_at == nil

      assert_email_sent(
        subject: "Confirm your OpenFn account",
        to: Swoosh.Email.Recipient.format(user)
      )
    end

    test "is not offered when the instance doesn't allow sign-up" do
      flags(allow_signup: false)

      build_conn()
      |> from_own_page()
      |> create_account(body(%{"terms_accepted" => true}))
      |> assert_unauthenticated(:unauthenticated, @bearer)
    end

    test "from anywhere but Lightning's own pages is refused as a request without a token" do
      flags(allow_signup: true)

      for origin <- [:cross, :none] do
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> then(fn conn ->
          if origin == :cross,
            do: put_req_header(conn, "sec-fetch-site", "cross-site"),
            else: conn
        end)
        |> create_account(body(%{"terms_accepted" => true}))
        |> assert_unauthenticated(:unauthenticated, @bearer)
      end
    end

    test "reports every problem with the body together, and signs no one in" do
      flags(allow_signup: true)
      insert(:user, email: "taken@example.com")

      conn =
        build_conn()
        |> from_own_page()
        |> create_account(%{
          "email" => "TAKEN@example.com",
          "password" => "short",
          "first_name" => "Ada",
          "last_name" => "Lovelace",
          "role" => "superuser"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/role",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/email",
          "code" => "taken",
          "detail" => "has already been taken"
        },
        %{
          "pointer" => "#/password",
          "code" => "too_short",
          "detail" => "should be at least 12 character(s)"
        },
        %{
          "pointer" => "#/terms_accepted",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert get_resp_header(conn, "set-cookie") == []
    end

    test "refuses terms that aren't accepted" do
      flags(allow_signup: true)

      build_conn()
      |> from_own_page()
      |> create_account(body(%{"terms_accepted" => false}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/terms_accepted",
          "code" => "must_accept",
          "detail" => "Please accept the terms and conditions to register."
        }
      ])
    end
  end

  test "a token still creates users as the service account does, and a person is refused" do
    flags(allow_signup: true)
    user = insert(:user)

    build_conn()
    |> session_conn(user)
    |> create_account(body(%{"terms_accepted" => true}))
    |> assert_problem(403, :forbidden, [])
  end
end
