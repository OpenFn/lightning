defmodule LightningWeb.API.Me.UpdatingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts.User
  alias Lightning.Repo
  alias Lightning.ServiceAccount.AccessToken

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    user =
      insert(:user,
        first_name: "Ada",
        last_name: "Lovelace",
        contact_preference: :critical
      )

    %{conn: put_req_header(conn, "accept", "application/json"), user: user}
  end

  defp document(attributes, data \\ %{}) do
    %{
      "data" => Map.merge(%{"type" => "users", "attributes" => attributes}, data)
    }
  end

  defp patch_me(conn, body), do: patch(conn, ~p"/api/me", Jason.encode!(body))

  defp with_token(conn, user) do
    conn
    |> put_req_header("content-type", "application/json")
    |> assign_bearer(user)
  end

  defp unchanged?(user) do
    Map.take(Repo.reload!(user), [:first_name, :last_name, :contact_preference]) ==
      Map.take(user, [:first_name, :last_name, :contact_preference])
  end

  describe "changing the signed-in person's basic information" do
    test "changes only what is sent, from Lightning's own app, and answers the account as GET does",
         %{conn: conn, user: user} do
      response =
        conn
        |> session_conn(user)
        |> patch_me(document(%{"first_name" => "Augusta"}))
        |> json_response(200)

      read =
        conn
        |> session_conn(user)
        |> get(~p"/api/me")
        |> json_response(200)

      assert response == read
      assert response["data"]["attributes"]["first_name"] == "Augusta"
      assert response["data"]["attributes"]["last_name"] == "Lovelace"
      assert response["data"]["attributes"]["contact_preference"] == "critical"

      assert %User{
               first_name: "Augusta",
               last_name: "Lovelace",
               contact_preference: :critical
             } = Repo.reload!(user)
    end

    test "changes every field at once with a personal access token", %{
      conn: conn,
      user: user
    } do
      response =
        conn
        |> with_token(user)
        |> patch_me(
          document(%{
            "first_name" => "Augusta",
            "last_name" => "King",
            "contact_preference" => "any"
          })
        )
        |> json_response(200)

      assert %{
               "first_name" => "Augusta",
               "last_name" => "King",
               "contact_preference" => "any"
             } = response["data"]["attributes"]

      assert %User{
               first_name: "Augusta",
               last_name: "King",
               contact_preference: :any
             } =
               Repo.reload!(user)
    end

    test "takes each contact preference, and back", %{conn: conn, user: user} do
      for preference <- ["any", "critical"] do
        conn
        |> with_token(user)
        |> patch_me(document(%{"contact_preference" => preference}))
        |> json_response(200)

        assert Atom.to_string(Repo.reload!(user).contact_preference) ==
                 preference
      end

      assert %User{first_name: "Ada", last_name: "Lovelace"} = Repo.reload!(user)
    end

    test "trims names, as the settings page does", %{conn: conn, user: user} do
      conn
      |> with_token(user)
      |> patch_me(
        document(%{"first_name" => "  Augusta ", "last_name" => "\tKing\n"})
      )
      |> json_response(200)

      assert %User{first_name: "Augusta", last_name: "King"} = Repo.reload!(user)
    end

    test "accepts the caller's own id, and a document with no attributes changes nothing",
         %{conn: conn, user: user} do
      conn
      |> with_token(user)
      |> patch_me(document(%{"last_name" => "King"}, %{"id" => user.id}))
      |> json_response(200)

      assert Repo.reload!(user).last_name == "King"

      response =
        conn
        |> with_token(user)
        |> patch_me(%{"data" => %{"type" => "users"}})
        |> json_response(200)

      assert response["data"]["attributes"]["last_name"] == "King"
    end

    test "leaves a stored contact preference alone when none is sent", %{
      conn: conn
    } do
      user = insert(:user, first_name: "Ada", contact_preference: :any)

      response =
        conn
        |> with_token(user)
        |> patch_me(document(%{"first_name" => "Augusta"}))
        |> json_response(200)

      assert response["data"]["attributes"]["contact_preference"] == "any"

      assert %User{first_name: "Augusta", contact_preference: :any} =
               Repo.reload!(user)
    end

    test "takes an empty or whitespace-only contact preference as the default, critical, whatever is stored",
         %{conn: conn} do
      for stored <- [nil, :critical, :any], preference <- ["", " ", "\t\n"] do
        user = insert(:user, first_name: "Ada")

        Repo.query!("UPDATE users SET contact_preference = $1 WHERE id = $2", [
          stored && Atom.to_string(stored),
          Ecto.UUID.dump!(user.id)
        ])

        response =
          conn
          |> with_token(user)
          |> patch_me(
            document(%{
              "first_name" => "Augusta",
              "contact_preference" => preference
            })
          )
          |> json_response(200)

        assert response["data"]["attributes"]["contact_preference"] ==
                 "critical"

        assert %User{first_name: "Augusta", contact_preference: :critical} =
                 Repo.reload!(user)
      end
    end
  end

  describe "auditing" do
    test "records a change to a name with the person as its actor", %{
      conn: conn,
      user: user
    } do
      conn
      |> with_token(user)
      |> patch_me(document(%{"first_name" => "Augusta"}))
      |> json_response(200)

      assert [audit] =
               Repo.all(
                 from a in Lightning.Auditing.Audit,
                   where: a.item_type == "user" and a.item_id == ^user.id
               )

      assert %{event: "updated", actor_id: actor_id, actor_type: :user} = audit
      assert actor_id == user.id
      assert audit.changes.before == %{"first_name" => "Ada"}
      assert audit.changes.after == %{"first_name" => "Augusta"}
    end

    test "records nothing when no audited field changes", %{
      conn: conn,
      user: user
    } do
      for attributes <- [
            %{"contact_preference" => "any"},
            %{"first_name" => "Ada"},
            %{}
          ] do
        conn
        |> with_token(user)
        |> patch_me(document(attributes))
        |> json_response(200)
      end

      assert Repo.all(
               from a in Lightning.Auditing.Audit,
                 where: a.item_type == "user" and a.item_id == ^user.id
             ) == []

      # The preference itself is saved; `Accounts.Audit` just doesn't record
      # it, as `update_user/3` never has.
      assert Repo.reload!(user).contact_preference == :any
    end

    test "records only the name when a name and the contact preference change together",
         %{conn: conn, user: user} do
      conn
      |> with_token(user)
      |> patch_me(
        document(%{"last_name" => "King", "contact_preference" => "any"})
      )
      |> json_response(200)

      assert [audit] =
               Repo.all(
                 from a in Lightning.Auditing.Audit,
                   where: a.item_type == "user" and a.item_id == ^user.id
               )

      assert audit.changes.before == %{"last_name" => "Lovelace"}
      assert audit.changes.after == %{"last_name" => "King"}

      assert %User{last_name: "King", contact_preference: :any} =
               Repo.reload!(user)
    end
  end

  describe "refusing a body" do
    test "refuses blank, null and whitespace names, and a null contact preference",
         %{conn: conn, user: user} do
      required = fn field ->
        %{
          "pointer" => "#/data/attributes/#{field}",
          "code" => "required",
          "detail" => "can't be blank"
        }
      end

      for {attributes, entries} <- [
            {%{"first_name" => ""}, [required.("first_name")]},
            {%{"first_name" => nil}, [required.("first_name")]},
            {%{"last_name" => "   "}, [required.("last_name")]},
            {%{"contact_preference" => nil}, [required.("contact_preference")]},
            {%{"first_name" => "", "last_name" => nil},
             [required.("first_name"), required.("last_name")]}
          ] do
        conn
        |> with_token(user)
        |> patch_me(document(attributes))
        |> assert_problem(422, :invalid, entries)
      end

      assert unchanged?(user)
    end

    test "refuses a null contact preference whatever is stored, changing nothing sent with it",
         %{conn: conn} do
      for stored <- [nil, :critical, :any] do
        user = insert(:user, first_name: "Ada")

        Repo.query!("UPDATE users SET contact_preference = $1 WHERE id = $2", [
          stored && Atom.to_string(stored),
          Ecto.UUID.dump!(user.id)
        ])

        conn
        |> with_token(user)
        |> patch_me(
          document(%{"first_name" => "Augusta", "contact_preference" => nil})
        )
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/contact_preference",
            "code" => "required",
            "detail" => "can't be blank"
          }
        ])

        assert %User{first_name: "Ada", contact_preference: ^stored} =
                 Repo.reload!(user)
      end
    end

    # No code path stores a NULL preference, but the column allows one
    # (`20240530115147` gives it a default, not NOT NULL). Such an account must
    # send a preference along with any other change, as `validate_required`
    # reads the stored value too.
    test "asks a person with no stored contact preference to send one",
         %{conn: conn} do
      user = insert(:user, first_name: "Ada")

      Repo.query!("UPDATE users SET contact_preference = NULL WHERE id = $1", [
        Ecto.UUID.dump!(user.id)
      ])

      conn
      |> with_token(user)
      |> patch_me(document(%{"first_name" => "Augusta"}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/contact_preference",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert %User{first_name: "Ada", contact_preference: nil} =
               Repo.reload!(user)

      conn
      |> with_token(user)
      |> patch_me(
        document(%{"first_name" => "Augusta", "contact_preference" => "any"})
      )
      |> json_response(200)

      assert %User{first_name: "Augusta", contact_preference: :any} =
               Repo.reload!(user)
    end

    test "refuses an unknown contact preference, a name too long or with control characters, and the wrong types",
         %{conn: conn, user: user} do
      entry = fn field, code, detail ->
        [
          %{
            "pointer" => "#/data/attributes/#{field}",
            "code" => code,
            "detail" => detail
          }
        ]
      end

      for {attributes, entries} <- [
            {%{"contact_preference" => "sometimes"},
             entry.("contact_preference", "not_allowed", "is invalid")},
            {%{"contact_preference" => ["any"]},
             entry.("contact_preference", "not_allowed", "is invalid")},
            {%{"first_name" => String.duplicate("a", 256)},
             entry.(
               "first_name",
               "too_long",
               "should be at most 255 character(s)"
             )},
            {%{"last_name" => "Love\u0000lace"},
             entry.("last_name", "format", "can't contain control characters")},
            {%{"first_name" => 42}, entry.("first_name", "type", "is invalid")}
          ] do
        conn
        |> with_token(user)
        |> patch_me(document(attributes))
        |> assert_problem(422, :invalid, entries)
      end

      assert unchanged?(user)
    end

    test "refuses every other user field as unknown, changing nothing, not even the fields it takes",
         %{conn: conn, user: user} do
      other =
        ~w(email password hashed_password role support_user disabled mfa_enabled
           scheduled_deletion confirmed confirmed_at github_oauth_token preferences
           inserted_at github_connected)

      attributes =
        other
        |> Map.new(&{&1, "x"})
        |> Map.put("first_name", "Augusta")

      conn
      |> with_token(user)
      |> patch_me(document(attributes))
      |> assert_problem(
        422,
        :invalid,
        for(
          key <- other,
          do: %{
            "pointer" => "#/data/attributes/#{key}",
            "code" => "unknown_key",
            "detail" => "is not accepted"
          }
        )
      )

      reloaded = Repo.reload!(user)
      assert unchanged?(user)
      assert reloaded.email == user.email
      assert reloaded.role == user.role
      assert reloaded.hashed_password == user.hashed_password
      assert reloaded.scheduled_deletion == nil
    end

    test "refuses another user's id, and leaves both accounts alone", %{
      conn: conn,
      user: user
    } do
      someone = insert(:user, first_name: "Grace")

      conn
      |> with_token(user)
      |> patch_me(document(%{"first_name" => "Mallory"}, %{"id" => someone.id}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        }
      ])

      assert unchanged?(user)
      assert Repo.reload!(someone).first_name == "Grace"
    end

    # Request's tests hold the rest of what a document must be.
    test "refuses a body that isn't a users resource document", %{
      conn: conn,
      user: user
    } do
      for {body, entries} <- [
            {%{"first_name" => "Augusta"},
             [
               %{
                 "pointer" => "#/data",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{"data" => %{"type" => "projects", "attributes" => %{}}},
             [
               %{
                 "pointer" => "#/data/type",
                 "code" => "not_allowed",
                 "detail" => ~s(must be "users")
               }
             ]},
            {%{"data" => %{"type" => "users", "attributes" => "Augusta"}},
             [
               %{
                 "pointer" => "#/data/attributes",
                 "code" => "type",
                 "detail" => "is invalid"
               }
             ]}
          ] do
        conn
        |> with_token(user)
        |> patch_me(body)
        |> assert_problem(422, :invalid, entries)
      end

      conn
      |> with_token(user)
      |> patch_me([document(%{"first_name" => "Augusta"})])
      |> assert_problem(400, :malformed, [])

      assert unchanged?(user)
    end
  end

  describe "stale writes" do
    test "an account another request deletes mid-update answers 409 concurrent_edit",
         %{conn: conn, user: user} do
      # The account is loaded with its token, so no query names the user's id
      # before the write itself. Signing in then records the token's use, the
      # first query to name the token's own id: deleting the account there
      # leaves the write to find no row.
      token = Lightning.Accounts.generate_api_token(user)
      %{id: token_id} = Repo.get_by!(Lightning.Accounts.UserToken, token: token)

      after_first_query("user_tokens", token_id, fn _id ->
        Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(user.id)])
      end)

      conn
      |> put_req_header("content-type", "application/json")
      |> assign_bearer(token)
      |> patch_me(document(%{"first_name" => "Augusta"}))
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.get(User, user.id)
    end
  end

  describe "who may reach it" do
    test "refuses the service account and a repo connection, whatever their grants",
         %{conn: conn, user: user} do
      {service_account, _account} =
        with_service_account(conn, AccessToken.scopes())

      repo_connection =
        assign_bearer(conn, insert(:project_repo_connection).access_token)

      for caller <- [service_account, repo_connection] do
        caller
        |> put_req_header("content-type", "application/json")
        |> patch_me(document(%{"first_name" => "Mallory"}))
        |> assert_problem(403, :forbidden, [])
      end

      assert unchanged?(user)
    end

    test "treats a session still waiting for its MFA code as no session", %{
      conn: conn,
      user: user
    } do
      conn
      |> session_conn(user, mfa_pending: true)
      |> patch_me(document(%{"first_name" => "Mallory"}))
      |> assert_problem(401, :unauthenticated, [])

      assert unchanged?(user)
    end

    test "refuses a session write without its CSRF token, and one from another site",
         %{conn: conn, user: user} do
      conn
      |> session_conn(user, csrf: false)
      |> patch_me(document(%{"first_name" => "Mallory"}))
      |> assert_problem(400, :invalid_header, [
        %{
          "header" => "x-csrf-token",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      conn
      |> session_conn(user, origin: :cross)
      |> patch_me(document(%{"first_name" => "Mallory"}))
      |> assert_problem(401, :unauthenticated, [])

      assert unchanged?(user)
    end
  end
end
