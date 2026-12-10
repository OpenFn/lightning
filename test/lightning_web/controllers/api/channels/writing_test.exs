defmodule LightningWeb.API.Channels.WritingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.ChannelsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers

  alias Lightning.Channels
  alias Lightning.Repo

  setup %{conn: conn}, do: member_conn(conn, :editor)

  defp entry(pointer, code, detail),
    do: %{"pointer" => pointer, "code" => code, "detail" => detail}

  describe "creating" do
    test "an editor creates a channel under the path id, with client and destination auth set separately",
         %{conn: conn, project: project, user: user} do
      id = Ecto.UUID.generate()
      wam = insert(:webhook_auth_method, project: project)
      {credential, project_credential} = linked_credential(project)

      conn =
        put_channel(conn, project.id, id, %{
          "name" => "dhis2-proxy",
          "destination_url" => "https://dhis2.example.org/api",
          "client_auth_method_ids" => [wam.id],
          "destination_credential_id" => credential.id
        })

      body = json_response(conn, 201)
      attrs = body["data"]["attributes"]

      assert body["data"]["id"] == id
      assert body["data"]["type"] == "channels"

      assert Map.drop(attrs, ["inserted_at", "updated_at"]) == %{
               "name" => "dhis2-proxy",
               "destination_url" => "https://dhis2.example.org/api",
               "enabled" => true,
               "lock_version" => 1,
               "url" => "#{LightningWeb.Endpoint.url()}/channels/#{id}",
               "client_auth_method_ids" => [wam.id],
               "destination_credential_id" => credential.id,
               "request_count" => 0,
               "last_activity" => nil
             }

      assert body["data"]["links"] == %{
               "self" =>
                 "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/channels/#{id}"
             }

      channel =
        Channels.get_channel(id,
          include: [:client_auth_methods, :destination_auth_method]
        )

      assert channel.project_id == project.id
      assert [%{webhook_auth_method_id: wam_id}] = channel.client_auth_methods
      assert wam_id == wam.id

      assert channel.destination_auth_method.project_credential_id ==
               project_credential.id

      assert [audit | _] =
               Repo.all(Lightning.Channels.Audit.base_query())
               |> Enum.filter(&(&1.item_id == id and &1.event == "created"))

      assert audit.actor_id == user.id
    end

    test "a channel with no auth methods is open", %{
      conn: conn,
      project: project
    } do
      id = Ecto.UUID.generate()

      conn =
        put_channel(conn, project.id, id, %{
          "name" => "open",
          "destination_url" => "https://example.org"
        })

      attrs = json_response(conn, 201)["data"]["attributes"]
      assert attrs["client_auth_method_ids"] == []
      assert attrs["destination_credential_id"] == nil
    end

    test "refuses a body with bad fields and references in one 422", %{
      conn: conn,
      project: project
    } do
      other_wam = insert(:webhook_auth_method, project: insert(:project))
      {other_credential, _} = linked_credential(insert(:project))
      insert(:channel, project: project, name: "taken")

      conn =
        put_channel(conn, project.id, Ecto.UUID.generate(), %{
          "name" => "taken",
          "destination_url" => "ftp://nope",
          "client_auth_method_ids" => [other_wam.id, "not-a-uuid"],
          "destination_credential_id" => other_credential.id,
          "colour" => "red"
        })

      body = assert_problem(conn, 422, :invalid)

      pointers =
        body["errors"] |> Enum.map(&{&1["pointer"], &1["code"]}) |> Enum.sort()

      assert pointers ==
               Enum.sort([
                 {"#/colour", "unknown_key"},
                 {"#/destination_url",
                  body["errors"]
                  |> Enum.find(&(&1["pointer"] == "#/destination_url"))
                  |> Map.get("code")},
                 {"#/client_auth_method_ids/0", "not_found"},
                 {"#/client_auth_method_ids/1", "type"},
                 {"#/destination_credential_id", "not_found"}
               ])

      refute Enum.any?(body["errors"], &(&1["pointer"] == "#/name"))
    end

    test "a taken name is a taken entry", %{conn: conn, project: project} do
      insert(:channel, project: project, name: "taken")

      conn =
        put_channel(conn, project.id, Ecto.UUID.generate(), %{
          "name" => "taken",
          "destination_url" => "https://example.org"
        })

      assert_problem(conn, 422, :invalid, [
        entry(
          "#/name",
          "taken",
          "A channel with this name already exists in this project"
        )
      ])
    end

    test "requires a name and a destination", %{conn: conn, project: project} do
      conn = put_channel(conn, project.id, Ecto.UUID.generate(), %{})

      assert_problem(conn, 422, :invalid, [
        entry("#/name", "required", "can't be blank"),
        entry("#/destination_url", "required", "can't be blank")
      ])
    end

    test "an id held by another project's channel is 409 id_taken", %{
      conn: conn,
      project: project
    } do
      elsewhere = insert(:channel, project: insert(:project))

      conn =
        put_channel(conn, project.id, elsewhere.id, %{
          "name" => "x",
          "destination_url" => "https://example.org"
        })

      assert_problem(conn, 409, :id_taken, [])
    end
  end

  describe "stale writes" do
    test "a change made by another request mid-write is 409 concurrent_edit",
         %{conn: conn, project: project} do
      channel = insert(:channel, project: project, name: "before")

      after_first_query("channels", channel.id, fn id ->
        Repo.query!(
          "UPDATE channels SET name = 'theirs', lock_version = lock_version + 1 WHERE id = $1",
          [id]
        )
      end)

      conn =
        put_channel(conn, project.id, channel.id, %{
          "name" => "mine",
          "destination_url" => channel.destination_url
        })

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Channels.get_channel(channel.id).name == "theirs"
    end
  end

  describe "replacing" do
    setup %{project: project} do
      wam_kept = insert(:webhook_auth_method, project: project)
      wam_dropped = insert(:webhook_auth_method, project: project)

      channel =
        insert(:channel,
          project: project,
          name: "before",
          channel_auth_methods: [
            build(:channel_auth_method,
              role: :client,
              webhook_auth_method: wam_kept
            ),
            build(:channel_auth_method,
              role: :client,
              webhook_auth_method: wam_dropped
            )
          ]
        )

      %{channel: channel, wam_kept: wam_kept}
    end

    test "an editor edits the channel, replacing its auth methods", %{
      conn: conn,
      project: project,
      channel: channel,
      wam_kept: wam_kept
    } do
      wam_new = insert(:webhook_auth_method, project: project)
      {credential, _} = linked_credential(project)

      conn =
        put_channel(conn, project.id, channel.id, %{
          "name" => "after",
          "destination_url" => "https://after.example.org",
          "client_auth_method_ids" => [wam_kept.id, wam_new.id],
          "destination_credential_id" => credential.id,
          "lock_version" => channel.lock_version
        })

      attrs = json_response(conn, 200)["data"]["attributes"]

      assert attrs["name"] == "after"
      assert attrs["destination_url"] == "https://after.example.org"

      assert attrs["client_auth_method_ids"] ==
               Enum.sort([wam_kept.id, wam_new.id])

      assert attrs["destination_credential_id"] == credential.id
      assert attrs["lock_version"] == channel.lock_version + 1
    end

    test "an editor turns the channel off and on", %{
      conn: conn,
      project: project,
      channel: channel,
      wam_kept: wam_kept
    } do
      body = %{
        "name" => "before",
        "destination_url" => channel.destination_url,
        "client_auth_method_ids" => [wam_kept.id]
      }

      off =
        put_channel(
          conn,
          project.id,
          channel.id,
          Map.put(body, "enabled", false)
        )

      assert json_response(off, 200)["data"]["attributes"]["enabled"] == false
      refute Channels.get_channel(channel.id).enabled

      on =
        put_channel(conn, project.id, channel.id, Map.put(body, "enabled", true))

      assert json_response(on, 200)["data"]["attributes"]["enabled"] == true
      assert Channels.get_channel(channel.id).enabled
    end

    test "sending the same body twice writes nothing the second time", %{
      conn: conn,
      project: project,
      channel: channel,
      wam_kept: wam_kept
    } do
      body = %{
        "name" => "steady",
        "destination_url" => channel.destination_url,
        "client_auth_method_ids" => [wam_kept.id]
      }

      first = put_channel(conn, project.id, channel.id, body)
      version = json_response(first, 200)["data"]["attributes"]["lock_version"]

      second = put_channel(conn, project.id, channel.id, body)

      assert json_response(second, 200)["data"]["attributes"]["lock_version"] ==
               version
    end

    test "a stale lock_version is 409 concurrent_edit and changes nothing", %{
      conn: conn,
      project: project,
      channel: channel
    } do
      conn =
        put_channel(conn, project.id, channel.id, %{
          "name" => "after",
          "destination_url" => "https://after.example.org",
          "lock_version" => channel.lock_version + 7
        })

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Channels.get_channel(channel.id).name == "before"
    end

    test "a body id that differs from the path is a mismatch", %{
      conn: conn,
      project: project,
      channel: channel
    } do
      conn =
        put_channel(conn, project.id, channel.id, %{
          "id" => Ecto.UUID.generate(),
          "name" => "before",
          "destination_url" => channel.destination_url
        })

      assert_problem(conn, 422, :invalid, [
        entry("#/id", "mismatch", "does not match the id in the path")
      ])
    end
  end
end
