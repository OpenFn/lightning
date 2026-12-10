defmodule LightningWeb.API.V3.Channels.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Channels.Channel
  alias Lightning.Channels.ChannelRequest
  alias Lightning.Repo

  setup %{conn: conn}, do: channel_callers(conn)

  defp channel_with_log(project) do
    channel = insert(:channel, project: project)
    snapshot = insert(:channel_snapshot, channel: channel)

    insert_list(3, :channel_request,
      channel: channel,
      channel_snapshot: snapshot
    )

    {channel, snapshot}
  end

  describe "deleting" do
    test "an editor deletes a channel and its whole request log at once",
         %{project: project, members: members} do
      {channel, _snapshot} = channel_with_log(project)
      {kept, _snapshot} = channel_with_log(project)

      conn =
        delete(
          members.editor,
          ~p"/api/v3/projects/#{project}/channels/#{channel}"
        )

      assert response(conn, 204) == ""
      refute Repo.get(Channel, channel.id)

      assert Repo.aggregate(
               where(ChannelRequest, channel_id: ^channel.id),
               :count
             ) == 0

      assert Repo.aggregate(where(ChannelRequest, channel_id: ^kept.id), :count) ==
               3
    end

    test "a viewer may not delete it", %{project: project, members: members} do
      {channel, _snapshot} = channel_with_log(project)

      members.viewer
      |> delete(~p"/api/v3/projects/#{project}/channels/#{channel}")
      |> assert_problem(403, :forbidden, [])

      assert Repo.get(Channel, channel.id)
    end
  end

  describe "stale writes" do
    test "a request recorded while the channel deletes answers 409 concurrent_edit and keeps the channel",
         %{project: project, members: members} do
      {channel, snapshot} = channel_with_log(project)

      # The audit event is written after the log is cleared and before the
      # channel row goes, which is the window a new request can land in.
      after_first_query("audit_events", channel.id, fn _id ->
        insert(:channel_request, channel: channel, channel_snapshot: snapshot)
      end)

      members.editor
      |> delete(~p"/api/v3/projects/#{project}/channels/#{channel}")
      |> assert_problem(409, :concurrent_edit, [])

      assert Repo.get(Channel, channel.id)
    end

    test "a channel another request deletes mid-replace answers 409 concurrent_edit",
         %{project: project, members: members} do
      channel = insert(:channel, project: project, name: "before")

      after_first_query("channels", channel.id, fn id ->
        Repo.query!("DELETE FROM channels WHERE id = $1", [id])
      end)

      members.editor
      |> put(
        ~p"/api/v3/projects/#{project}/channels/#{channel}",
        channel_document(%{
          "name" => "after",
          "destination_url" => channel.destination_url
        })
      )
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.get(Channel, channel.id)
    end
  end
end
