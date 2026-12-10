defmodule LightningWeb.API.Access.SigningUpTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Config.API, as: ConfigAPI

  @body %{
    "email" => "ada@example.com",
    "password" => "a long enough password",
    "first_name" => "Ada",
    "last_name" => "Lovelace",
    "terms_accepted" => true
  }

  defp stub_flags(flags) do
    Mox.stub(Lightning.MockConfig, :check_flag?, fn flag ->
      Keyword.get_lazy(flags, flag, fn -> ConfigAPI.check_flag?(flag) end)
    end)
  end

  defp sign_up(body \\ @body),
    do: build_conn() |> from_own_page() |> post(~p"/api/users", body)

  defp signed_in_as(conn) do
    conn
    |> recycle()
    |> from_own_page()
    |> get(~p"/api/session")
    |> json_response(200)
    |> get_in(["data", "user_id"])
  end

  describe "first setup" do
    @tag create_initial_user: false
    test "makes the first account the superuser and signs it in" do
      stub_flags(allow_first_setup: true, allow_signup: false)

      conn = sign_up()
      user = Accounts.get_user_by_email("ada@example.com")

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "users",
                 "id" => user.id,
                 "attributes" => %{
                   "email" => "ada@example.com",
                   "first_name" => "Ada",
                   "last_name" => "Lovelace",
                   "role" => "superuser"
                 },
                 "links" => %{
                   "self" =>
                     LightningWeb.Endpoint.url() <> "/api/users/#{user.id}"
                 }
               }
             }

      assert signed_in_as(conn) == user.id
      refute Accounts.needs_setup?()
    end

    # Every test but these starts with a superuser.
    test "is blocked once a superuser exists, where sign-up is off" do
      stub_flags(allow_first_setup: true, allow_signup: false)

      sign_up() |> assert_problem(501, :not_implemented, [])
      refute Accounts.get_user_by_email("ada@example.com")
    end

    @tag create_initial_user: false
    test "is blocked when first setup is off, as with a service account, where sign-up is off" do
      stub_flags(allow_first_setup: false, allow_signup: false)

      sign_up() |> assert_problem(501, :not_implemented, [])
      refute Accounts.get_user_by_email("ada@example.com")
    end
  end

  describe "signing up" do
    test "makes an ordinary user, signs them in and emails a confirmation link" do
      stub_flags(allow_first_setup: false, allow_signup: true)

      conn = sign_up()
      user = Accounts.get_user_by_email("ada@example.com")

      assert %{"role" => "user"} = json_response(conn, 201)["data"]["attributes"]
      assert user.confirmed_at == nil
      assert signed_in_as(conn) == user.id

      assert_email_sent(
        subject: "Confirm your OpenFn account",
        to: [{"Ada Lovelace", "ada@example.com"}]
      )
    end

    test "is not offered on an instance with sign-up off" do
      stub_flags(allow_first_setup: false, allow_signup: false)

      sign_up() |> assert_problem(501, :not_implemented, [])
      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "reports every problem with the body together, and creates no one" do
      stub_flags(allow_first_setup: false, allow_signup: true)
      insert(:user, email: "taken@example.com")

      body = %{
        "email" => "TAKEN@example.com",
        "password" => "short",
        "first_name" => "Ada",
        "last_name" => "Lovelace",
        "role" => "superuser"
      }

      sign_up(body)
      |> assert_problem(422, :invalid, [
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

      refute Accounts.get_user_by_email("ada@example.com")
    end

    test "refuses terms that weren't accepted" do
      stub_flags(allow_first_setup: false, allow_signup: true)

      sign_up(%{@body | "terms_accepted" => false})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/terms_accepted",
          "code" => "must_accept",
          "detail" => "Please accept the terms and conditions to register."
        }
      ])
    end

    test "is refused to a request from another site, which is no visitor" do
      stub_flags(allow_first_setup: false, allow_signup: true)

      build_conn()
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("accept", "application/json")
      |> post(~p"/api/users", @body)
      |> assert_problem(401, :unauthenticated, [])

      refute Accounts.get_user_by_email("ada@example.com")
    end
  end

  describe "after signing up" do
    test "the person can sign out, and sign back in with their password" do
      stub_flags(allow_first_setup: false, allow_signup: true)

      signed_up = sign_up()
      user_id = signed_in_as(signed_up)

      session =
        signed_up
        |> recycle()
        |> from_own_page()
        |> get(~p"/api/session")

      csrf = json_response(session, 200)["data"]["csrf_token"]

      signed_out =
        session
        |> recycle()
        |> from_own_page()
        |> put_req_header("x-csrf-token", csrf)
        |> delete(~p"/api/session")

      assert signed_out.status == 204

      signed_out
      |> recycle()
      |> from_own_page()
      |> get(~p"/api/session")
      |> assert_problem(401, :unauthenticated, [])

      signed_in =
        build_conn()
        |> from_own_page()
        |> post(~p"/api/session", %{
          email: @body["email"],
          password: @body["password"]
        })

      assert %{"state" => "signed_in", "user_id" => ^user_id} =
               json_response(signed_in, 201)["data"]
    end
  end
end
