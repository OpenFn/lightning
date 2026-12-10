defmodule LightningWeb.API.Channels.WritingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import Lightning.RaceHelpers
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Channels
  alias Lightning.Channels.Channel
  alias Lightning.Channels.ChannelRequest
  alias Lightning.Repo

  setup do
    {project, users} = project_with_members()
    %{project: project, users: users}
  end

  defp audit_events(channel_id) do
    Repo.all(
      from a in Lightning.Auditing.Audit,
        where: a.item_id == ^channel_id and a.item_type == "channel",
        select: a.event,
        order_by: a.inserted_at
    )
  end

  describe "creating" do
    test "an editor creates a channel under the path id, with client and destination auth set apart",
         %{conn: conn, project: project, users: users} do
      wam = insert(:webhook_auth_method, project: project)
      credential = insert(:credential, user: users.editor)
      insert(:project_credential, project: project, credential: credential)
      id = Ecto.UUID.generate()

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, id, %{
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
               "url" => LightningWeb.Endpoint.url() <> "/channels/#{id}",
               "client_auth_method_ids" => [wam.id],
               "destination_credential_id" => credential.id,
               "request_count" => 0,
               "last_activity" => nil
             }

      assert body["data"]["links"]["self"] ==
               LightningWeb.Endpoint.url() <>
                 "/api/projects/#{project.id}/channels/#{id}"

      assert %Channel{name: "dhis2-proxy"} = Repo.get(Channel, id)
      assert "created" in audit_events(id)
    end

    test "a channel with no auth is open and has no destination credential",
         %{conn: conn, project: project, users: users} do
      id = Ecto.UUID.generate()

      conn =
        conn
        |> as(users.owner)
        |> put_channel(project.id, id, %{
          "name" => "open",
          "destination_url" => "https://example.org",
          "enabled" => false
        })

      attrs = json_response(conn, 201)["data"]["attributes"]
      assert attrs["client_auth_method_ids"] == []
      assert attrs["destination_credential_id"] == nil
      assert attrs["enabled"] == false
    end

    test "refuses a body with missing, malformed, unknown and taken fields",
         %{conn: conn, project: project, users: users} do
      insert(:channel, project: project, name: "taken")

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, Ecto.UUID.generate(), %{
          "destination_url" => "ftp://nope",
          "enabled" => "maybe",
          "colour" => "blue"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/destination_url",
          "code" => "format",
          "detail" => "must be either a http or https URL"
        },
        %{
          "pointer" => "#/name",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{"pointer" => "#/enabled", "code" => "type", "detail" => "is invalid"},
        %{
          "pointer" => "#/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])
    end

    test "ids in the body that aren't UUIDs are type entries", %{
      conn: conn,
      project: project,
      users: users
    } do
      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, Ecto.UUID.generate(), %{
          "name" => "x",
          "destination_url" => "https://example.org",
          "client_auth_method_ids" => ["nope"],
          "destination_credential_id" => "nope"
        })

      assert %{"errors" => errors} = assert_problem(conn, 422, :invalid)

      assert Enum.sort(Enum.map(errors, &{&1["pointer"], &1["code"]})) == [
               {"#/client_auth_method_ids", "type"},
               {"#/destination_credential_id", "type"}
             ]
    end

    test "a taken name is a taken entry", %{
      conn: conn,
      project: project,
      users: users
    } do
      insert(:channel, project: project, name: "taken")

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, Ecto.UUID.generate(), %{
          "name" => "taken",
          "destination_url" => "https://example.org"
        })

      assert %{"errors" => [%{"pointer" => "#/name", "code" => "taken"}]} =
               assert_problem(conn, 422, :invalid)
    end

    test "auth methods and credentials from another project name nothing",
         %{conn: conn, project: project, users: users} do
      other = insert(:project)
      foreign_wam = insert(:webhook_auth_method, project: other)
      own_wam = insert(:webhook_auth_method, project: project)
      foreign_credential = insert(:credential, user: users.editor)
      insert(:project_credential, project: other, credential: foreign_credential)

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, Ecto.UUID.generate(), %{
          "name" => "x",
          "destination_url" => "https://example.org",
          "client_auth_method_ids" => [own_wam.id, foreign_wam.id],
          "destination_credential_id" => foreign_credential.id
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/client_auth_method_ids/1",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        },
        %{
          "pointer" => "#/destination_credential_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end
  end

  describe "editing" do
    test "replaces the configuration, the full set of client auth methods and the destination",
         %{conn: conn, project: project, users: users} do
      %{channel: channel} = full_channel(project)
      new_wam = insert(:webhook_auth_method, project: project)

      conn =
        conn
        |> as(users.admin)
        |> put_channel(project.id, channel.id, %{
          "name" => "renamed",
          "destination_url" => "https://new.example.org",
          "client_auth_method_ids" => [new_wam.id],
          "destination_credential_id" => nil,
          "lock_version" => 0
        })

      attrs = json_response(conn, 200)["data"]["attributes"]
      assert attrs["name"] == "renamed"
      assert attrs["destination_url"] == "https://new.example.org"
      assert attrs["client_auth_method_ids"] == [new_wam.id]
      assert attrs["destination_credential_id"] == nil
      assert attrs["lock_version"] == 1
      assert "updated" in audit_events(channel.id)
    end

    test "sending the same body again changes nothing", %{
      conn: conn,
      project: project,
      users: users
    } do
      %{channel: channel, wam: wam, credential: credential} =
        full_channel(project)

      body = %{
        "name" => channel.name,
        "destination_url" => channel.destination_url,
        "client_auth_method_ids" => [wam.id],
        "destination_credential_id" => credential.id
      }

      conn =
        conn |> as(users.editor) |> put_channel(project.id, channel.id, body)

      assert json_response(conn, 200)["data"]["attributes"]["lock_version"] == 0
      assert audit_events(channel.id) == []
    end

    test "a stale lock_version is 409 concurrent_edit", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project, lock_version: 3)

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, channel.id, %{
          "name" => "new",
          "destination_url" => channel.destination_url,
          "lock_version" => 2
        })

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Repo.get(Channel, channel.id).name == channel.name
    end

    test "another edit mid-write is 409 concurrent_edit", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project)

      after_first_query("channels", channel.id, fn dumped ->
        Repo.query!(
          "UPDATE channels SET lock_version = lock_version + 1, name = 'theirs' WHERE id = $1",
          [dumped]
        )
      end)

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, channel.id, %{
          "name" => "mine",
          "destination_url" => channel.destination_url
        })

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Repo.get(Channel, channel.id).name == "theirs"
    end

    test "an id held by another project's channel is 409 id_taken", %{
      conn: conn,
      project: project,
      users: users
    } do
      other = insert(:channel)

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, other.id, %{
          "name" => "x",
          "destination_url" => "https://example.org"
        })

      assert_problem(conn, 409, :id_taken, [])
    end
  end

  describe "turning off and on" do
    test "an editor disables and re-enables a channel", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project)

      body = %{
        "name" => channel.name,
        "destination_url" => channel.destination_url
      }

      off =
        build_conn()
        |> as(users.editor)
        |> put_channel(project.id, channel.id, Map.put(body, "enabled", false))

      assert json_response(off, 200)["data"]["attributes"]["enabled"] == false
      refute Repo.get(Channel, channel.id).enabled

      on =
        conn
        |> as(users.editor)
        |> put_channel(project.id, channel.id, Map.put(body, "enabled", true))

      assert json_response(on, 200)["data"]["attributes"]["enabled"] == true
      assert Repo.get(Channel, channel.id).enabled
    end
  end

  describe "deleting" do
    test "deletes the channel and its request log at once", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project)
      channel_request(channel)
      channel_request(channel)

      conn =
        conn
        |> as(users.editor)
        |> delete("/api/projects/#{project.id}/channels/#{channel.id}")

      assert response(conn, 204) == ""
      refute Repo.get(Channel, channel.id)

      assert Repo.aggregate(
               from(r in ChannelRequest, where: r.channel_id == ^channel.id),
               :count
             ) == 0

      assert "deleted" in audit_events(channel.id)
    end

    test "a request recorded mid-delete is 409 concurrent_edit", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project)

      after_first_query("audit_events", channel.id, fn _dumped ->
        channel_request(channel)
      end)

      conn =
        conn
        |> as(users.editor)
        |> delete("/api/projects/#{project.id}/channels/#{channel.id}")

      assert_problem(conn, 409, :concurrent_edit, [])
      assert Channels.get_channel(channel.id)
    end
  end

  describe "who may write" do
    test "viewers, non-members and the service account are refused alike", %{
      conn: conn,
      project: project,
      users: users
    } do
      channel = insert(:channel, project: project)
      outsider = insert(:user)

      {sa_conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(
          put_req_header(conn, "accept", "application/json"),
          ["projects:write"]
        )

      body = %{"name" => "x", "destination_url" => "https://example.org"}

      for caller <- [
            as(build_conn(), users.viewer),
            as(build_conn(), outsider),
            sa_conn
          ],
          id <- [channel.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert_problem(
          put_channel(caller, project.id, id, body),
          403,
          :forbidden,
          []
        )

        assert_problem(
          delete(caller, "/api/projects/#{project.id}/channels/#{id}"),
          403,
          :forbidden,
          []
        )
      end
    end

    test "a permitted caller hears 404 and 400 for the id", %{
      project: project,
      users: users
    } do
      missing =
        build_conn()
        |> as(users.editor)
        |> delete("/api/projects/#{project.id}/channels/#{Ecto.UUID.generate()}")

      assert_problem(missing, 404, :not_found, [])

      malformed =
        build_conn()
        |> as(users.editor)
        |> put_channel(project.id, "not-a-uuid", %{})

      assert_problem(malformed, 400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end

    test "a project scheduled for deletion is 409", %{conn: conn, users: users} do
      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
          project_users: [
            build(:project_user, user: users.editor, role: :editor)
          ]
        )

      conn =
        conn
        |> as(users.editor)
        |> put_channel(project.id, Ecto.UUID.generate(), %{
          "name" => "x",
          "destination_url" => "https://example.org"
        })

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end
  end
end
