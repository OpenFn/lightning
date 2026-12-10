defmodule LightningWeb.API.MaintenanceControllerTest do
  # async: false because the icon refresh stubs Lightning.Adaptors.StrategyMock,
  # which the adaptor scheduler's own process calls.
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Mox

  alias Lightning.Accounts

  setup :set_mox_global

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp as(conn, user), do: assign_bearer(conn, Accounts.generate_api_token(user))

  defp superuser_conn(conn), do: as(conn, insert(:user, role: :superuser))

  describe "POST /api/adaptors/refreshes" do
    test "a superuser queues a catalogue refresh and hears 202 at once", %{
      conn: conn
    } do
      conn = conn |> superuser_conn() |> post(~p"/api/adaptors/refreshes")

      assert json_response(conn, 202) == %{"data" => %{"state" => "queued"}}
    end
  end

  describe "POST /api/adaptors/icon_refreshes" do
    test "refetches the icons and answers with how many changed", %{conn: conn} do
      stub(Lightning.Adaptors.StrategyMock, :fetch_icons, fn _opts ->
        {:ok, %{}}
      end)

      conn = conn |> superuser_conn() |> post(~p"/api/adaptors/icon_refreshes")

      assert %{"data" => %{"updated" => updated, "unchanged" => unchanged}} =
               json_response(conn, 200)

      assert is_integer(updated) and is_integer(unchanged)
    end

    test "a failed fetch answers 503 service_unavailable", %{conn: conn} do
      stub(Lightning.Adaptors.StrategyMock, :fetch_icons, fn _opts ->
        {:error, :boom}
      end)

      conn = conn |> superuser_conn() |> post(~p"/api/adaptors/icon_refreshes")

      assert_problem(conn, 503, :service_unavailable, [])
    end
  end

  describe "GET /api/usage_metrics" do
    test "says whether metrics are sent, where, and how the instance identifies itself",
         %{conn: conn} do
      stub(Lightning.MockConfig, :usage_tracking_enabled?, fn -> true end)

      stub(Lightning.MockConfig, :usage_tracking_cleartext_uuids_enabled?, fn ->
        false
      end)

      stub(Lightning.MockConfig, :usage_tracking_host, fn ->
        "https://impact.example.com"
      end)

      %{instance_id: instance_id} =
        insert(:usage_tracking_daily_report_configuration)

      conn = conn |> superuser_conn() |> get(~p"/api/usage_metrics")

      assert json_response(conn, 200) == %{
               "data" => %{
                 "enabled" => true,
                 "cleartext_uuids" => false,
                 "host" => "https://impact.example.com",
                 "instance_id" => instance_id,
                 "hashed_id" => Base.encode16(:crypto.hash(:sha256, instance_id))
               }
             }
    end

    test "reports disabled metrics, with no identity before a report configuration exists",
         %{conn: conn} do
      stub(Lightning.MockConfig, :usage_tracking_enabled?, fn -> false end)

      data =
        conn
        |> superuser_conn()
        |> get(~p"/api/usage_metrics")
        |> json_response(200)
        |> Map.fetch!("data")

      assert %{"enabled" => false, "instance_id" => nil, "hashed_id" => nil} =
               data
    end
  end

  describe "who may reach it" do
    test "a person who isn't a superuser and the service account are refused on every route",
         %{conn: conn} do
      {service_account, _} =
        with_service_account(conn, [
          "users:write",
          "projects:write",
          "audit:read"
        ])

      for caller <- [as(conn, insert(:user)), service_account],
          request <- [
            &post(&1, ~p"/api/adaptors/refreshes"),
            &post(&1, ~p"/api/adaptors/icon_refreshes"),
            &get(&1, ~p"/api/usage_metrics")
          ] do
        caller |> request.() |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
