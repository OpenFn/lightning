defmodule LightningWeb.API.V3.Account.UpdatingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import Lightning.Factories

  alias Lightning.Accounts
  alias Lightning.Repo

  defp doc(id, attributes),
    do: %{"data" => %{"type" => "users", "id" => id, "attributes" => attributes}}

  defp patch_self(conn, user, attributes),
    do: patch(conn, ~p"/api/v3/users/#{user.id}", doc(user.id, attributes))

  defp token_conn(user) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header(
      "authorization",
      "Bearer " <> Accounts.generate_api_token(user)
    )
  end

  describe "changing your name" do
    test "with a personal access token, answers the account with the new names" do
      user = insert(:user)

      body =
        user
        |> token_conn()
        |> patch_self(user, %{"first_name" => "Ada", "last_name" => "Lovelace"})
        |> json_response(200)

      assert body["data"]["attributes"]["first_name"] == "Ada"
      assert body["data"]["attributes"]["last_name"] == "Lovelace"

      assert %{first_name: "Ada", last_name: "Lovelace"} =
               Repo.reload!(user)
    end

    test "with a session token, signs nobody out" do
      user = insert(:user)
      other_session = Accounts.generate_user_session_token(user)
      conn = session_conn(build_conn(), user)

      conn = patch_self(conn, user, %{"first_name" => "Grace"})

      assert json_response(conn, 200)["data"]["attributes"]["first_name"] ==
               "Grace"

      assert Accounts.get_user_by_session_token(other_session)
    end

    test "a blank name is one 422 pointing at it, and changes nothing" do
      user = insert(:user)

      conn =
        user |> token_conn() |> patch_self(user, %{"first_name" => ""})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/first_name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert Repo.reload!(user).first_name == user.first_name
    end
  end

  describe "who may change an account" do
    test "another person's id, or one that isn't a UUID, is 403 for anyone" do
      user = insert(:user)
      other = insert(:user)

      for id <- [other.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn =
          user
          |> token_conn()
          |> patch(~p"/api/v3/users/#{id}", doc(id, %{"first_name" => "X"}))

        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.reload!(other).first_name == other.first_name
    end

    test "a key a person may not change is an unknown key" do
      user = insert(:user)

      conn = user |> token_conn() |> patch_self(user, %{"role" => "superuser"})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/role",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      assert Repo.reload!(user).role == :user
    end
  end

  describe "opting in to experimental features" do
    test "turns them on and off with either token, read back on the account" do
      user = insert(:user)

      on =
        user
        |> token_conn()
        |> patch_self(user, %{"experimental_features" => true})
        |> json_response(200)

      assert on["data"]["attributes"]["experimental_features"] == true
      assert Accounts.experimental_features_enabled?(Repo.reload!(user))

      off =
        build_conn()
        |> session_conn(user)
        |> patch_self(user, %{"experimental_features" => false})
        |> json_response(200)

      assert off["data"]["attributes"]["experimental_features"] == false
      refute Accounts.experimental_features_enabled?(Repo.reload!(user))
    end

    test "anything but true or false is a type entry" do
      user = insert(:user)

      conn =
        user
        |> token_conn()
        |> patch_self(user, %{"experimental_features" => "yes"})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/experimental_features",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end
  end
end
