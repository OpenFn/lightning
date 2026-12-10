Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin04Test do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers
  import Swoosh.TestAssertions

  # ADMIN-04: Superuser can delete a user. Over the API: DELETE /api/users/:id
  # and DELETE /api/users/:id/scheduled_deletion, service account with
  # users:write.

  defp emailed?(email, address) do
    Enum.any?(email.to, fn
      {_, ^address} -> true
      ^address -> true
      _ -> false
    end)
  end

  @tag story: "ADMIN-04", story_line: "story"
  test "ADMIN-04 story an administrator deletes a user" do
    user = insert(:user)
    conn = service_account_conn(["users:write"])

    resp = delete(conn, "/api/users/#{user.id}")

    assert resp.status == 204
    assert resp.resp_body == ""
    refute is_nil(reload(user).scheduled_deletion)
  end

  @tag story: "ADMIN-04", story_line: "req:1"
  test "ADMIN-04 req:1 deletion is scheduled and cancellable; the user is locked out and emailed at once" do
    user = insert(:user)
    user_conn = pat_conn(user)

    # Their token works before.
    assert get(user_conn, "/api/projects").status == 200

    conn = service_account_conn(["users:write"])
    resp = delete(conn, "/api/users/#{user.id}")
    assert resp.status == 204

    scheduled = reload(user)
    refute is_nil(scheduled.scheduled_deletion)
    assert scheduled.disabled == true

    # Emailed at once.
    address = user.email
    assert_email_sent(fn email -> emailed?(email, address) end)

    # Locked out at once: their access token is refused.
    assert get(user_conn, "/api/projects").status == 401

    # A second delete answers that it is already scheduled.
    again = delete(conn, "/api/users/#{user.id}")
    assert again.status == 409
    assert code(again) == "scheduled_for_deletion"

    # Cancellable.
    cancel = delete(conn, "/api/users/#{user.id}/scheduled_deletion")
    assert %{"data" => data} = json_response(cancel, 200)
    assert data["id"] == user.id

    cancelled = reload(user)
    assert is_nil(cancelled.scheduled_deletion)
    assert cancelled.disabled == false
  end

  @tag story: "ADMIN-04", story_line: "req:2"
  test "ADMIN-04 req:2 superusers cannot be deleted" do
    superuser = insert(:user, role: :superuser)
    conn = service_account_conn(["users:write"])

    resp = delete(conn, "/api/users/#{superuser.id}")

    assert resp.status == 422
    assert code(resp) == "invalid"

    assert [%{"code" => "not_allowed", "path" => "id"}] =
             Enum.map(body(resp)["errors"], &Map.take(&1, ["code", "path"]))

    assert is_nil(reload(superuser).scheduled_deletion)
  end

  @tag story: "ADMIN-04", story_line: "cross:auth.missing_grant"
  test "ADMIN-04 cross:auth.missing_grant a token without users:write is refused" do
    user = insert(:user)
    conn = service_account_conn(["users:read"])

    resp = delete(conn, "/api/users/#{user.id}")

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "users:write"
    assert is_nil(reload(user).scheduled_deletion)
  end
end
