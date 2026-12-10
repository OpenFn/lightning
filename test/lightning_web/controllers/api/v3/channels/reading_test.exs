defmodule LightningWeb.API.V3.Channels.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn}, do: channel_callers(conn)

  defp channel_with_auth(project) do
    wam = insert(:webhook_auth_method, project: project)
    credential = insert(:credential, user: insert(:user))
    pc = insert(:project_credential, project: project, credential: credential)

    channel =
      insert(:channel,
        project: project,
        name: "dhis2-proxy",
        destination_url: "https://dhis2.example.org/api",
        channel_auth_methods: [
          build(:channel_auth_method, role: :client, webhook_auth_method: wam),
          build(:channel_auth_method,
            role: :destination,
            webhook_auth_method: nil,
            project_credential: pc
          )
        ]
      )

    {channel, wam, credential}
  end

  describe "reading" do
    test "a viewer reads a channel with its auth, url and request count",
         %{project: project, members: members} do
      {channel, wam, credential} = channel_with_auth(project)
      snapshot = insert(:channel_snapshot, channel: channel)
      started_at = ~U[2026-01-02 03:04:05.000000Z]

      insert(:channel_request,
        channel: channel,
        channel_snapshot: snapshot,
        started_at: started_at
      )

      conn =
        get(members.viewer, ~p"/api/v3/projects/#{project}/channels/#{channel}")

      self =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/channels/#{channel.id}"

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "channels",
                 "id" => channel.id,
                 "attributes" => %{
                   "name" => "dhis2-proxy",
                   "destination_url" => "https://dhis2.example.org/api",
                   "enabled" => true,
                   "lock_version" => 0,
                   "url" =>
                     "#{LightningWeb.Endpoint.url()}/channels/#{channel.id}",
                   "client_auth_method_ids" => [wam.id],
                   "destination_credential_id" => credential.id,
                   "request_count" => 1,
                   "last_activity" => "2026-01-02T03:04:05.000000Z",
                   "inserted_at" => DateTime.to_iso8601(channel.inserted_at),
                   "updated_at" => DateTime.to_iso8601(channel.updated_at)
                 },
                 "relationships" => %{},
                 "links" => %{"self" => self}
               },
               "links" => %{"self" => self}
             }
    end

    test "a channel in another project is not found", %{
      members: members,
      project: project
    } do
      other = insert(:channel, project: insert(:project))

      members.viewer
      |> get(~p"/api/v3/projects/#{project}/channels/#{other}")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "listing" do
    test "a page of the project's channels by name, with the project's totals",
         %{project: project, members: members} do
      b = insert(:channel, project: project, name: "b")
      a = insert(:channel, project: project, name: "a")
      insert(:channel, project: project, name: "c")
      insert(:channel, project: insert(:project), name: "elsewhere")
      snapshot = insert(:channel_snapshot, channel: b)
      insert_list(2, :channel_request, channel: b, channel_snapshot: snapshot)

      body =
        members.viewer
        |> get(~p"/api/v3/projects/#{project}/channels?page_size=2")
        |> json_response(200)

      assert Enum.map(
               body["data"],
               &{&1["id"], &1["attributes"]["request_count"]}
             ) ==
               [{a.id, 0}, {b.id, 2}]

      assert body["meta"] == %{
               "page_number" => 1,
               "page_size" => 2,
               "total_entries" => 3,
               "total_pages" => 2,
               "total_channels" => 3,
               "total_requests" => 2
             }

      base =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/channels"

      assert body["links"]["next"] == base <> "?page=2&page_size=2"
    end
  end
end
