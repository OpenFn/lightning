defmodule LightningWeb.API.Channels.ReadingAndDeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.ChannelsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers

  alias Lightning.Channels
  alias Lightning.Channels.ChannelRequest
  alias Lightning.Repo

  describe "reading" do
    setup %{conn: conn}, do: member_conn(conn, :viewer)

    test "a viewer lists the project's channels by name, with the project's totals",
         %{conn: conn, project: project} do
      b = insert(:channel, project: project, name: "b")
      a = insert(:channel, project: project, name: "a")
      insert(:channel, project: insert(:project), name: "elsewhere")

      started = ~U[2026-01-01 00:00:00.000000Z]
      log_request(a, started_at: started)
      log_request(a, started_at: started)
      log_request(b, started_at: started)

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/channels?page_size=1")
        |> json_response(200)

      assert [%{"id" => id, "attributes" => attrs}] = body["data"]
      assert id == a.id
      assert attrs["request_count"] == 2
      assert attrs["last_activity"] == "2026-01-01T00:00:00.000000Z"

      assert body["meta"] == %{"total_channels" => 2, "total_requests" => 3}

      base = "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/channels"

      assert body["links"] == %{
               "self" => "#{base}?page=1&page_size=1",
               "first" => "#{base}?page=1&page_size=1",
               "last" => "#{base}?page=2&page_size=1",
               "next" => "#{base}?page=2&page_size=1",
               "prev" => nil
             }
    end

    test "a viewer reads one channel", %{conn: conn, project: project} do
      channel = insert(:channel, project: project, name: "one", enabled: false)

      body =
        conn
        |> get(~p"/api/projects/#{project.id}/channels/#{channel.id}")
        |> json_response(200)

      assert body["data"]["id"] == channel.id
      assert body["data"]["attributes"]["name"] == "one"
      assert body["data"]["attributes"]["enabled"] == false
    end
  end

  describe "who may reach it" do
    test "callers without permission hear 403 whatever the id; permitted ones hear 404 or 400",
         %{conn: conn} do
      for {role, verb, expect} <- [
            {:viewer, :get, :permitted},
            {:viewer, :put, :forbidden},
            {:viewer, :delete, :forbidden},
            {:editor, :delete, :permitted},
            {:admin, :delete, :permitted},
            {:owner, :delete, :permitted}
          ] do
        %{conn: conn, project: project} = member_conn(conn, role)
        existing = insert(:channel, project: project)

        for {id, permitted_answer} <- [
              {existing.id, nil},
              {Ecto.UUID.generate(), {404, :not_found, []}},
              {"not-a-uuid",
               {400, :invalid_parameter, [not_a_uuid_entry(%{"path" => "id"})]}}
            ] do
          path = "/api/projects/#{project.id}/channels/#{id}"

          conn =
            case verb do
              :get -> get(conn, path)
              :delete -> delete(conn, path)
              :put -> put_channel(conn, project.id, id, %{})
            end

          case {expect, permitted_answer} do
            {:forbidden, _} ->
              assert_problem(conn, 403, :forbidden, [])

            {:permitted, {status, code, entries}} ->
              assert_problem(conn, status, code, entries)

            {:permitted, nil} ->
              assert conn.status in [200, 204]
          end
        end
      end
    end

    test "someone who isn't a collaborator hears 403 for the project's channels",
         %{conn: conn} do
      %{conn: conn} = member_conn(conn, :owner)
      project = insert(:project)
      channel = insert(:channel, project: project)

      for path <- [
            "/api/projects/#{project.id}/channels",
            "/api/projects/#{project.id}/channels/#{channel.id}",
            "/api/projects/#{project.id}/channel_requests",
            "/api/projects/#{Ecto.UUID.generate()}/channels"
          ] do
        conn |> get(path) |> assert_problem(403, :forbidden, [])
      end
    end

    test "a member hears 409 for a project scheduled for deletion",
         %{conn: conn} do
      %{conn: conn, project: project} = member_conn(conn, :editor)

      project
      |> Ecto.Changeset.change(
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      conn
      |> get(~p"/api/projects/#{project.id}/channels")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "the service account is refused, and needs projects:write first", %{
      conn: conn
    } do
      project = insert(:project)
      channel = insert(:channel, project: project)

      {without, _} =
        Lightning.ServiceAccountHelpers.with_service_account(conn, ["users:read"])

      without
      |> put_req_header("accept", "application/json")
      |> get(~p"/api/projects/#{project.id}/channels/#{channel.id}")
      |> assert_problem(403, :insufficient_scope, [])

      {with_grant, _} =
        Lightning.ServiceAccountHelpers.with_service_account(conn, [
          "projects:write"
        ])

      with_grant
      |> put_req_header("accept", "application/json")
      |> get(~p"/api/projects/#{project.id}/channels/#{channel.id}")
      |> assert_problem(403, :forbidden, [])
    end

    test "a project that requires MFA refuses a member without it", %{conn: conn} do
      %{conn: conn, project: project} = member_conn(conn, :owner)
      project |> Ecto.Changeset.change(requires_mfa: true) |> Repo.update!()

      conn
      |> get(~p"/api/projects/#{project.id}/channels")
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "deleting" do
    setup %{conn: conn}, do: member_conn(conn, :editor)

    test "an editor deletes the channel and its request log at once", %{
      conn: conn,
      project: project
    } do
      channel = insert(:channel, project: project)
      request = log_request(channel)
      insert(:channel_event, channel_request: request)

      kept =
        log_request(insert(:channel, project: project))

      conn = delete(conn, ~p"/api/projects/#{project.id}/channels/#{channel.id}")

      assert response(conn, 204) == ""
      assert Channels.get_channel(channel.id) == nil
      assert Repo.get(ChannelRequest, request.id) == nil
      assert Repo.get(ChannelRequest, kept.id)
    end

    test "a request recorded while deleting is 409 concurrent_edit", %{
      conn: conn,
      project: project
    } do
      channel = insert(:channel, project: project)

      # Once the history is gone and the deletion is audited, a request
      # arrives before the channel row is deleted.
      after_first_query("audit_events", channel.id, fn _id ->
        log_request(channel)
      end)

      conn = delete(conn, ~p"/api/projects/#{project.id}/channels/#{channel.id}")

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Channels.get_channel(channel.id)
    end
  end
end
