defmodule LightningWeb.API.AuditEventsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers, only: [with_pat: 2, put_project: 3]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    superuser =
      insert(:user, role: :superuser, first_name: "Ada", last_name: "Admin")

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      superuser: superuser
    }
  end

  describe "reading the audit trail" do
    test "shows who changed what, and when, newest first", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project, name: "before")

      conn
      |> with_pat(superuser)
      |> put_project(project.id, %{name: "after"})
      |> json_response(200)

      body =
        conn
        |> with_pat(superuser)
        |> get(~p"/api/audit_events?item_id=#{project.id}")
        |> json_response(200)

      assert [%{"id" => id, "attributes" => %{"inserted_at" => at}}] =
               body["data"]

      assert body["data"] == [
               %{
                 "type" => "audit_events",
                 "id" => id,
                 "attributes" => %{
                   "event" => "name_updated",
                   "item_type" => "project",
                   "item_id" => project.id,
                   "actor_type" => "user",
                   "actor_id" => superuser.id,
                   "actor_display" => "Ada Admin (#{superuser.email})",
                   "changes" => %{
                     "before" => %{"name" => "before"},
                     "after" => %{"name" => "after"}
                   },
                   "metadata" => %{},
                   "inserted_at" => at
                 },
                 "relationships" => %{},
                 "links" => %{}
               }
             ]

      assert body["links"]["self"] =~ "item_id=#{project.id}"
    end

    test "filters by event, item type, actor and time", %{
      conn: conn,
      superuser: superuser
    } do
      project = insert(:project, name: "before")

      conn
      |> with_pat(superuser)
      |> put_project(project.id, %{name: "after", description: "new"})
      |> json_response(200)

      for {query, count} <- [
            {"event=name_updated", 1},
            {"item_type=project&actor_id=#{superuser.id}", 2},
            {"item_type=workflow", 0},
            {"inserted_after=2000-01-01T00:00:00Z", 2},
            {"inserted_before=2000-01-01T00:00:00Z", 0}
          ] do
        body =
          conn
          |> with_pat(superuser)
          |> get("/api/audit_events?" <> query)
          |> json_response(200)

        assert length(body["data"]) == count, query
      end
    end

    test "a filter that can't be read is 400 invalid_parameter", %{
      conn: conn,
      superuser: superuser
    } do
      conn
      |> with_pat(superuser)
      |> get(~p"/api/audit_events?item_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        %{"parameter" => "item_id", "code" => "type", "detail" => "is invalid"}
      ])
    end

    test "a person who isn't a superuser is refused", %{conn: conn} do
      conn
      |> with_pat(insert(:user))
      |> get(~p"/api/audit_events")
      |> assert_problem(403, :forbidden, [])
    end

    test "the service account needs audit:read", %{conn: conn} do
      {account, _key} = service_account_with_key()
      Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)

      conn
      |> with_scopes(account, ["users:read"])
      |> get(~p"/api/audit_events")
      |> assert_problem(403, :insufficient_scope, [])

      assert conn
             |> with_scopes(account, ["audit:read"])
             |> get(~p"/api/audit_events")
             |> json_response(200)
    end
  end
end
