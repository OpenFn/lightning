defmodule LightningWeb.API.Admin.InstanceTest do
  use LightningWeb.ConnCase, async: true
  use Mimic

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts

  setup %{conn: conn} do
    superuser =
      insert(:user, role: :superuser, first_name: "Root", last_name: "Admin")

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> with_pat(superuser),
      superuser: superuser
    }
  end

  defp person_conn do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> with_pat(insert(:user))
  end

  describe "ADMIN-14 reviewing the audit trail" do
    test "shows who changed what, and when, newest first, with filters", %{
      conn: conn,
      superuser: superuser
    } do
      user = insert(:user)

      {:ok, _} =
        Accounts.update_user(user, %{first_name: "Changed"}, superuser)

      other = insert(:user)
      {:ok, _} = Accounts.update_user(other, %{last_name: "Else"}, superuser)

      body =
        conn
        |> get(~p"/api/audit_events?item_type=user&item_id=#{user.id}")
        |> json_response(200)

      assert [
               %{
                 "type" => "audit_events",
                 "id" => _,
                 "attributes" => %{
                   "event" => "updated",
                   "item_type" => "user",
                   "item_id" => item_id,
                   "actor_type" => "user",
                   "actor_id" => actor_id,
                   "actor_display" => display,
                   "changes" => %{
                     "before" => %{"first_name" => _},
                     "after" => %{"first_name" => "Changed"}
                   },
                   "inserted_at" => inserted_at
                 }
               }
             ] = body["data"]

      assert item_id == user.id
      assert actor_id == superuser.id
      assert display == "Root Admin (#{superuser.email})"
      assert {:ok, _, 0} = DateTime.from_iso8601(inserted_at)
      assert body["meta"]["total_entries"] == 1
      assert body["links"]["self"] =~ "item_id=#{user.id}"

      all =
        conn
        |> get(~p"/api/audit_events?actor_id=#{superuser.id}")
        |> json_response(200)

      assert length(all["data"]) == 2

      future =
        conn
        |> get(~p"/api/audit_events?inserted_after=2999-01-01T00:00:00Z")
        |> json_response(200)

      assert future["data"] == []
    end

    test "a bad filter answers 400", %{conn: conn} do
      conn =
        get(conn, ~p"/api/audit_events?item_id=nope&inserted_after=yesterday")

      body = assert_problem(conn, 400, :invalid_parameter)

      assert body["errors"] |> Enum.map(& &1["parameter"]) |> Enum.sort() ==
               ["inserted_after", "item_id"]
    end

    test "credential bodies in metadata are left out", %{conn: conn} do
      event =
        Lightning.Repo.insert!(%Lightning.Auditing.Audit{
          event: "updated",
          item_type: "credential",
          item_id: Ecto.UUID.generate(),
          actor_type: :user,
          actor_id: Ecto.UUID.generate(),
          metadata: %{
            "credential_bodies" => %{"main" => "secret"},
            "note" => "x"
          }
        })

      body =
        conn
        |> get(~p"/api/audit_events?item_id=#{event.item_id}")
        |> json_response(200)

      assert [
               %{
                 "attributes" => %{
                   "metadata" => %{"note" => "x"},
                   "actor_display" => "(User deleted)"
                 }
               }
             ] =
               body["data"]
    end

    test "a person who isn't a superuser is refused; the service account needs audit:read" do
      assert_problem(
        get(person_conn(), ~p"/api/audit_events"),
        403,
        :forbidden,
        []
      )

      {sa, account} =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> with_service_account(["users:read"])

      assert_problem(get(sa, ~p"/api/audit_events"), 403, :insufficient_scope)

      ok =
        sa |> with_scopes(account, ["audit:read"]) |> get(~p"/api/audit_events")

      assert %{"data" => _} = json_response(ok, 200)
    end
  end

  describe "ADMIN-12 refreshing the adaptor catalogue" do
    test "starts a refresh and answers 202", %{conn: conn} do
      Mimic.expect(Lightning.Adaptors, :refresh, fn -> :ok end)

      assert conn |> post(~p"/api/adaptor_catalogue/refreshes") |> response(202) ==
               ""
    end

    test "answers 503 when the catalogue can't be reached", %{conn: conn} do
      Mimic.expect(Lightning.Adaptors, :refresh, fn -> {:error, :unavailable} end)

      assert_problem(
        post(conn, ~p"/api/adaptor_catalogue/refreshes"),
        503,
        :service_unavailable,
        []
      )
    end

    test "is refused to anyone but a superuser" do
      Mimic.reject(&Lightning.Adaptors.refresh/0)

      assert_problem(
        post(person_conn(), ~p"/api/adaptor_catalogue/refreshes"),
        403,
        :forbidden,
        []
      )
    end
  end

  describe "ADMIN-13 refreshing adaptor icons" do
    test "answers how many icons changed", %{conn: conn} do
      Mimic.expect(Lightning.Adaptors, :refresh_icons, fn ->
        {:ok, %{updated: 2, unchanged: 5}}
      end)

      assert conn |> post(~p"/api/adaptor_icons/refreshes") |> json_response(200) ==
               %{"data" => %{"updated" => 2, "unchanged" => 5}}
    end

    test "answers 503 when the refresh fails", %{conn: conn} do
      Mimic.expect(Lightning.Adaptors, :refresh_icons, fn ->
        {:error, :timeout}
      end)

      assert_problem(
        post(conn, ~p"/api/adaptor_icons/refreshes"),
        503,
        :service_unavailable,
        []
      )
    end

    test "is refused to anyone but a superuser" do
      Mimic.reject(&Lightning.Adaptors.refresh_icons/0)

      assert_problem(
        post(person_conn(), ~p"/api/adaptor_icons/refreshes"),
        403,
        :forbidden,
        []
      )
    end
  end

  describe "ADMIN-16 seeing whether usage metrics are sent" do
    test "a superuser reads the usage tracking setting", %{conn: conn} do
      body = conn |> get(~p"/api/usage_tracking") |> json_response(200)

      assert %{
               "data" => %{
                 "enabled" => enabled,
                 "host" => _,
                 "cleartext_uuids" => cleartext
               }
             } = body

      assert enabled == (Lightning.Config.usage_tracking_enabled?() == true)
      assert is_boolean(cleartext)
    end

    test "is refused to anyone but a superuser" do
      assert_problem(
        get(person_conn(), ~p"/api/usage_tracking"),
        403,
        :forbidden,
        []
      )
    end
  end
end
