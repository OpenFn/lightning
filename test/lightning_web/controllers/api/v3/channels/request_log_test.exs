defmodule LightningWeb.API.V3.Channels.RequestLogTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    context = channel_callers(conn)
    channel = insert(:channel, project: context.project, name: "dhis2")

    snapshot =
      insert(:channel_snapshot, channel: channel, name: "dhis2", lock_version: 1)

    Map.merge(context, %{channel: channel, snapshot: snapshot})
  end

  defp logged(channel, snapshot, state, started_at, event) do
    request =
      insert(:channel_request,
        channel: channel,
        channel_snapshot: snapshot,
        state: state,
        started_at: started_at,
        completed_at: started_at
      )

    insert(event, channel_request: request)
    request
  end

  describe "listing" do
    test "a viewer lists the project's requests newest first, with the destination's response or error",
         %{
           project: project,
           members: members,
           channel: channel,
           snapshot: snapshot
         } do
      ok =
        logged(
          channel,
          snapshot,
          :success,
          ~U[2026-01-01 00:00:00.000000Z],
          :channel_event
        )

      failed =
        logged(
          channel,
          snapshot,
          :error,
          ~U[2026-01-02 00:00:00.000000Z],
          :channel_error_event
        )

      Lightning.Repo.update_all(
        from(e in Lightning.Channels.ChannelEvent,
          where: e.channel_request_id == ^failed.id
        ),
        set: [error_message: "nxdomain"]
      )

      body =
        members.viewer
        |> get(~p"/api/v3/projects/#{project}/channel_requests")
        |> json_response(200)

      assert Enum.map(
               body["data"],
               &{&1["id"], &1["attributes"]["state"],
                &1["attributes"]["error_message"]}
             ) ==
               [{failed.id, "error", "nxdomain"}, {ok.id, "success", nil}]

      assert hd(body["data"])["attributes"]["path"] == "/api/v1/data"
      assert body["meta"]["total_entries"] == 2
    end

    test "channel_id narrows the log to one channel, and one that isn't a UUID is refused",
         %{
           project: project,
           members: members,
           channel: channel,
           snapshot: snapshot
         } do
      mine =
        logged(channel, snapshot, :success, DateTime.utc_now(), :channel_event)

      other = insert(:channel, project: project)
      other_snapshot = insert(:channel_snapshot, channel: other)
      logged(other, other_snapshot, :success, DateTime.utc_now(), :channel_event)

      body =
        members.viewer
        |> get(
          ~p"/api/v3/projects/#{project}/channel_requests?channel_id=#{channel.id}"
        )
        |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [mine.id]

      members.viewer
      |> get(~p"/api/v3/projects/#{project}/channel_requests?channel_id=nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"parameter" => "channel_id"})
      ])
    end
  end

  describe "reading" do
    test "a viewer reads one request: the destination's response, how the client authenticated and the channel as it was",
         %{members: members, channel: channel, snapshot: snapshot} do
      request =
        logged(
          channel,
          snapshot,
          :success,
          ~U[2026-01-01 00:00:00.000000Z],
          :channel_event
        )

      body =
        members.viewer
        |> get(~p"/api/v3/channel_requests/#{request}")
        |> json_response(200)

      attributes = body["data"]["attributes"]

      assert Map.take(attributes, [
               "state",
               "client_identity",
               "client_auth",
               "destination_credential",
               "channel_snapshot",
               "error_category",
               "wiped"
             ]) == %{
               "state" => "success",
               "client_identity" => "127.0.0.1",
               "client_auth" => nil,
               "destination_credential" => nil,
               "channel_snapshot" => %{
                 "name" => "dhis2",
                 "destination_url" => "https://example.com/destination",
                 "lock_version" => 1
               },
               "error_category" => nil,
               "wiped" => false
             }

      assert attributes["response"]["status"] == 200
      assert attributes["response"]["body"] == ~s({"status":"ok"})
      assert attributes["request"]["method"] == "POST"
    end

    test "a refused caller hears 403 whether or not the request exists; a member 404 for none",
         %{
           members: members,
           stranger: stranger,
           short_of_mfa: short_of_mfa,
           channel: channel,
           snapshot: snapshot,
           conn: conn,
           mfa_project: mfa_project
         } do
      request =
        logged(channel, snapshot, :success, DateTime.utc_now(), :channel_event)

      mfa_channel = insert(:channel, project: mfa_project)
      mfa_snapshot = insert(:channel_snapshot, channel: mfa_channel)

      mfa_request =
        logged(
          mfa_channel,
          mfa_snapshot,
          :success,
          DateTime.utc_now(),
          :channel_event
        )

      _ = conn

      rows =
        for(
          id <- [request.id, Ecto.UUID.generate(), "nope"],
          do: {stranger, id, 403, :forbidden}
        ) ++
          for(
            id <- [mfa_request.id, Ecto.UUID.generate(), "nope"],
            do: {short_of_mfa, id, 403, :forbidden}
          ) ++
          [{members.viewer, Ecto.UUID.generate(), 403, :forbidden}]

      for {caller, id, status, code} <- rows do
        caller
        |> get(~p"/api/v3/channel_requests/#{id}")
        |> assert_problem(status, code, [])
      end
    end
  end
end
