defmodule LightningWeb.API.MaintenanceTest do
  # async: false because the icon refresh stubs Lightning.Adaptors.StrategyMock
  # globally, which the singleton Scheduler GenServer needs to see.
  use LightningWeb.ConnCase, async: false

  import Mox
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2]
  import Lightning.Factories

  setup :set_mox_global

  setup %{conn: conn} do
    %{
      conn: put_req_header(conn, "accept", "application/json"),
      superuser: insert(:user, role: :superuser)
    }
  end

  describe "refreshing the adaptor catalogue" do
    test "a superuser queues it and gets 202", %{
      conn: conn,
      superuser: superuser
    } do
      assert conn
             |> with_pat(superuser)
             |> post(~p"/api/adaptor_refreshes")
             |> json_response(202) == %{"data" => %{"status" => "queued"}}
    end
  end

  describe "refreshing adaptor icons" do
    test "a superuser refetches them and gets the counts", %{
      conn: conn,
      superuser: superuser
    } do
      stub(Lightning.Adaptors.StrategyMock, :fetch_icons, fn _opts ->
        {:ok, %{}}
      end)

      assert %{"data" => %{"updated" => updated, "unchanged" => unchanged}} =
               conn
               |> with_pat(superuser)
               |> post(~p"/api/adaptor_icon_refreshes")
               |> json_response(200)

      assert is_integer(updated) and is_integer(unchanged)
    end
  end

  describe "reading the usage metrics setting" do
    test "a superuser sees whether metrics are sent and where", %{
      conn: conn,
      superuser: superuser
    } do
      stub(Lightning.MockConfig, :usage_tracking_enabled?, fn -> true end)

      assert %{"data" => data} =
               conn
               |> with_pat(superuser)
               |> get(~p"/api/instance/usage_metrics")
               |> json_response(200)

      assert %{"enabled" => true, "cleartext_uuids" => _, "host" => _} = data
      assert Map.has_key?(data, "instance_id")
    end
  end

  describe "who may reach it" do
    test "a person who isn't a superuser gets 403 on every route", %{conn: conn} do
      person = with_pat(conn, insert(:user))

      for {verb, path} <- [
            {:post, "/api/adaptor_refreshes"},
            {:post, "/api/adaptor_icon_refreshes"},
            {:get, "/api/instance/usage_metrics"}
          ] do
        person
        |> dispatch(@endpoint, verb, path, nil)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
