defmodule LightningWeb.API.V3.Me.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.ServiceAccount.AccessToken

  setup %{conn: conn} do
    %{conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "reading who is signed in" do
    test "answers the caller's account, signed in to Lightning's own app", %{
      conn: conn
    } do
      user =
        insert(:user,
          email: "ada@example.org",
          first_name: "Ada",
          last_name: "Lovelace",
          mfa_enabled: true
        )

      self = "#{LightningWeb.Endpoint.url()}/api/v3/me"

      response =
        conn
        |> session_conn(user)
        |> get(~p"/api/v3/me")
        |> json_response(200)

      assert response == %{
               "data" => %{
                 "type" => "users",
                 "id" => user.id,
                 "attributes" => %{
                   "email" => "ada@example.org",
                   "first_name" => "Ada",
                   "last_name" => "Lovelace",
                   "mfa_enabled" => true,
                   "role" => "user",
                   "support_user" => false,
                   "inserted_at" => DateTime.to_iso8601(user.inserted_at),
                   "contact_preference" => "critical",
                   "scheduled_deletion" => nil,
                   "github_connected" => false
                 },
                 "relationships" => %{},
                 "links" => %{"self" => self}
               },
               "links" => %{"self" => self}
             }
    end

    test "answers a personal token's owner, a superuser's role, support staff and their settings included",
         %{
           conn: conn
         } do
      user =
        insert(:user,
          role: :superuser,
          mfa_enabled: false,
          support_user: true,
          contact_preference: :any,
          github_oauth_token: %{"access_token" => "gho_secret"}
        )

      response =
        conn
        |> assign_bearer(Lightning.Accounts.generate_api_token(user))
        |> get(~p"/api/v3/me")
        |> json_response(200)

      assert response["data"]["id"] == user.id

      assert response["data"]["attributes"] == %{
               "email" => user.email,
               "first_name" => user.first_name,
               "last_name" => user.last_name,
               "mfa_enabled" => false,
               "role" => "superuser",
               "support_user" => true,
               "inserted_at" => DateTime.to_iso8601(user.inserted_at),
               "contact_preference" => "any",
               "scheduled_deletion" => nil,
               "github_connected" => true
             }
    end

    test "answers a person who never stored a contact preference as critical, as the settings page shows them",
         %{conn: conn} do
      user = insert(:user)

      Lightning.Repo.query!(
        "UPDATE users SET contact_preference = NULL WHERE id = $1",
        [Ecto.UUID.dump!(user.id)]
      )

      response =
        conn
        |> assign_bearer(Lightning.Accounts.generate_api_token(user))
        |> get(~p"/api/v3/me")
        |> json_response(200)

      assert response["data"]["attributes"]["contact_preference"] == "critical"
    end
  end

  describe "who may reach it" do
    test "the service account and a repo connection are refused, whatever their grants",
         %{conn: conn} do
      {service_account, _account} =
        with_service_account(conn, AccessToken.scopes())

      repo_connection =
        assign_bearer(conn, insert(:project_repo_connection).access_token)

      for caller <- [service_account, repo_connection],
          path <- [
            ~p"/api/v3/me",
            ~p"/api/v3/me/memberships",
            ~p"/api/v3/me/tokens"
          ] do
        caller
        |> get(path)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
