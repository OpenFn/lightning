defmodule LightningWeb.API.AuditEventControllerTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp as(conn, user), do: assign_bearer(conn, Accounts.generate_api_token(user))

  defp audit(attrs) do
    insert(
      :audit,
      Keyword.merge(
        [
          event: "updated",
          item_type: "project",
          item_id: Ecto.UUID.generate(),
          actor_type: :user
        ],
        attrs
      )
    )
  end

  describe "reading the audit trail" do
    test "a superuser sees who changed what, and when, newest first", %{
      conn: conn
    } do
      ada =
        insert(:user,
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com"
        )

      item_id = Ecto.UUID.generate()

      older =
        audit(
          actor_id: ada.id,
          item_id: item_id,
          inserted_at: ~U[2026-01-01 00:00:00.000000Z],
          changes: %{
            before: %{"description" => "old"},
            after: %{"description" => "new"}
          }
        )

      newer =
        audit(
          actor_id: ada.id,
          event: "created",
          inserted_at: ~U[2026-02-01 00:00:00.000000Z],
          changes: %{after: %{"name" => "p"}},
          metadata: %{"credential_bodies" => "secret", "kept" => true}
        )

      body =
        conn
        |> as(insert(:user, role: :superuser))
        |> get(~p"/api/audit_events")
        |> json_response(200)

      assert [first, second] = body["data"]
      assert first["id"] == newer.id

      assert first["attributes"]["metadata"] == %{"kept" => true}
      assert first["attributes"]["changes"] == %{"after" => %{"name" => "p"}}

      assert second == %{
               "type" => "audit_events",
               "id" => older.id,
               "attributes" => %{
                 "event" => "updated",
                 "item_type" => "project",
                 "item_id" => item_id,
                 "actor_type" => "user",
                 "actor_id" => ada.id,
                 "actor_display" => "Ada Lovelace (ada@example.com)",
                 "changes" => %{
                   "before" => %{"description" => "old"},
                   "after" => %{"description" => "new"}
                 },
                 "metadata" => %{},
                 "inserted_at" => "2026-01-01T00:00:00Z"
               }
             }
    end

    test "filters by item, actor, event and date range", %{conn: conn} do
      actor = insert(:user)
      item_id = Ecto.UUID.generate()

      match =
        audit(
          actor_id: actor.id,
          item_id: item_id,
          inserted_at: ~U[2026-03-01 00:00:00.000000Z]
        )

      audit(actor_id: actor.id, inserted_at: ~U[2026-03-01 00:00:00.000000Z])

      audit(
        actor_id: actor.id,
        item_id: item_id,
        event: "created",
        inserted_at: ~U[2026-03-01 00:00:00.000000Z]
      )

      audit(
        actor_id: actor.id,
        item_id: item_id,
        inserted_at: ~U[2025-03-01 00:00:00.000000Z]
      )

      query =
        URI.encode_query(%{
          item_type: "project",
          item_id: item_id,
          actor_id: actor.id,
          event: "updated",
          inserted_after: "2026-01-01T00:00:00Z",
          inserted_before: "2027-01-01T00:00:00Z"
        })

      ids =
        conn
        |> as(insert(:user, role: :superuser))
        |> get("/api/audit_events?" <> query)
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [match.id]
    end

    test "a filter that can't be read answers 400 naming it", %{conn: conn} do
      conn =
        conn
        |> as(insert(:user, role: :superuser))
        |> get(~p"/api/audit_events?item_id=nope&inserted_after=yesterday")

      assert_problem(conn, 400, :invalid_parameter, [
        %{
          "parameter" => "item_id",
          "code" => "invalid",
          "detail" => "is invalid"
        },
        %{
          "parameter" => "inserted_after",
          "code" => "invalid",
          "detail" => "is invalid"
        }
      ])
    end

    test "the service account needs audit:read", %{conn: conn} do
      audit(actor_type: :user, actor_id: Ecto.UUID.generate())

      {with_grant, _} = with_service_account(conn, ["audit:read"])

      assert [_ | _] =
               with_grant
               |> get(~p"/api/audit_events")
               |> json_response(200)
               |> Map.fetch!("data")

      {without, _} = with_service_account(conn, ["projects:write"])

      assert_problem(
        get(without, ~p"/api/audit_events"),
        403,
        :insufficient_scope,
        []
      )
    end

    test "a person who isn't a superuser is forbidden", %{conn: conn} do
      assert_problem(
        conn |> as(insert(:user)) |> get(~p"/api/audit_events"),
        403,
        :forbidden,
        []
      )
    end
  end
end
