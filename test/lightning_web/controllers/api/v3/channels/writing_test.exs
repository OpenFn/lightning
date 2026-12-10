defmodule LightningWeb.API.V3.Channels.WritingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ChannelsHelpers
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Auditing.Audit
  alias Lightning.Channels
  alias Lightning.Repo

  setup %{conn: conn}, do: channel_callers(conn)

  defp put_channel(caller, project, id, attributes, body_id \\ nil) do
    put(
      caller,
      ~p"/api/v3/projects/#{project}/channels/#{id}",
      channel_document(attributes, body_id)
    )
  end

  defp audit_events(channel_id),
    do:
      Repo.all(from a in Audit, where: a.item_id == ^channel_id, select: a.event)
      |> Enum.sort()

  describe "creating" do
    test "an editor creates a channel under the path's id, client and destination auth set separately",
         %{project: project, members: members, users: users} do
      id = Ecto.UUID.generate()
      wam = insert(:webhook_auth_method, project: project)
      credential = insert(:credential, user: users.editor)
      insert(:project_credential, project: project, credential: credential)

      conn =
        put_channel(members.editor, project, id, %{
          "name" => "dhis2-proxy",
          "destination_url" => "https://dhis2.example.org/api",
          "client_auth_method_ids" => [wam.id],
          "destination_credential_id" => credential.id
        })

      body = json_response(conn, 201)
      assert body["data"]["id"] == id

      assert Map.take(body["data"]["attributes"], [
               "name",
               "destination_url",
               "enabled",
               "client_auth_method_ids",
               "destination_credential_id",
               "request_count"
             ]) == %{
               "name" => "dhis2-proxy",
               "destination_url" => "https://dhis2.example.org/api",
               "enabled" => true,
               "client_auth_method_ids" => [wam.id],
               "destination_credential_id" => credential.id,
               "request_count" => 0
             }

      channel = Channels.get_channel_with_auth(id)
      assert channel.project_id == project.id
      assert [%{webhook_auth_method_id: wam_id}] = channel.client_auth_methods
      assert wam_id == wam.id

      assert channel.destination_auth_method.project_credential.credential_id ==
               credential.id

      assert "created" in audit_events(id)
    end

    test "an open channel with no auth at all", %{
      project: project,
      members: members
    } do
      id = Ecto.UUID.generate()

      body =
        members.admin
        |> put_channel(project, id, %{
          "name" => "open",
          "destination_url" => "https://x.example.org"
        })
        |> json_response(201)

      assert body["data"]["attributes"]["client_auth_method_ids"] == []
      assert body["data"]["attributes"]["destination_credential_id"] == nil
    end

    test "the service account, holding projects:write, creates a channel and is recorded as its creator",
         %{project: project, service_account: service_account} do
      id = Ecto.UUID.generate()

      service_account
      |> put_channel(project, id, %{
        "name" => "svc",
        "destination_url" => "https://x.example.org"
      })
      |> json_response(201)

      assert [%{actor_type: :service_account}] =
               Repo.all(
                 from a in Audit,
                   where: a.item_id == ^id and a.event == "created"
               )
    end

    test "an id held by another project's channel is 409 id_taken",
         %{project: project, members: members} do
      other = insert(:channel, project: insert(:project))

      members.editor
      |> put_channel(project, other.id, %{
        "name" => "n",
        "destination_url" => "https://x.example.org"
      })
      |> assert_problem(409, :id_taken, [])
    end
  end

  describe "refusing a body" do
    test "every problem with the body in one 422", %{
      project: project,
      members: members
    } do
      insert(:channel, project: project, name: "taken")
      foreign_wam = insert(:webhook_auth_method, project: insert(:project))
      unlinked = insert(:credential, user: insert(:user))

      conn =
        put_channel(members.editor, project, Ecto.UUID.generate(), %{
          "destination_url" => "not a url",
          "client_auth_method_ids" => [foreign_wam.id, "nope"],
          "destination_credential_id" => unlinked.id,
          "colour" => "red"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/attributes/client_auth_method_ids/0",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        },
        %{
          "pointer" => "#/data/attributes/client_auth_method_ids/1",
          "code" => "type",
          "detail" => "is not a UUID"
        },
        %{
          "pointer" => "#/data/attributes/destination_credential_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        },
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "required",
          "detail" => "can't be blank"
        }
        | url_entries(conn)
      ])
    end

    test "a name the project's other channel has is a taken entry",
         %{project: project, members: members} do
      insert(:channel, project: project, name: "taken")

      conn =
        put_channel(members.editor, project, Ecto.UUID.generate(), %{
          "name" => "taken",
          "destination_url" => "https://x.example.org"
        })

      body = assert_problem(conn, 422, :invalid)

      assert [%{"pointer" => "#/data/attributes/name", "code" => "taken"}] =
               body["errors"]
    end
  end

  # The URL validator's wording belongs to `Lightning.Validators`; take what
  # it says, but insist it points at the field.
  defp url_entries(conn) do
    for %{"pointer" => "#/data/attributes/destination_url"} = entry <-
          Jason.decode!(conn.resp_body)["errors"],
        do: entry
  end

  describe "replacing" do
    setup %{project: project} do
      old = insert(:webhook_auth_method, project: project)

      channel =
        insert(:channel,
          project: project,
          name: "before",
          channel_auth_methods: [
            build(:channel_auth_method, role: :client, webhook_auth_method: old)
          ]
        )

      %{channel: channel, old_wam: old}
    end

    test "an editor edits the name, url and client auth; lock_version moves on",
         %{project: project, members: members, channel: channel} do
      new = insert(:webhook_auth_method, project: project)

      body =
        members.editor
        |> put_channel(project, channel.id, %{
          "name" => "after",
          "destination_url" => "https://after.example.org",
          "client_auth_method_ids" => [new.id],
          "lock_version" => 0
        })
        |> json_response(200)

      assert body["data"]["attributes"]["name"] == "after"

      assert body["data"]["attributes"]["destination_url"] ==
               "https://after.example.org"

      assert body["data"]["attributes"]["client_auth_method_ids"] == [new.id]
      assert body["data"]["attributes"]["lock_version"] == 1
      assert "updated" in audit_events(channel.id)
    end

    test "an editor turns a channel off and back on",
         %{project: project, members: members, channel: channel, old_wam: old} do
      for {enabled, version} <- [{false, 1}, {true, 2}] do
        body =
          members.editor
          |> put_channel(project, channel.id, %{
            "name" => "before",
            "destination_url" => channel.destination_url,
            "client_auth_method_ids" => [old.id],
            "enabled" => enabled
          })
          |> json_response(200)

        assert body["data"]["attributes"]["enabled"] == enabled
        assert body["data"]["attributes"]["lock_version"] == version
      end

      assert Channels.get_channel(channel.id).enabled
    end

    test "sending the same body again writes nothing",
         %{project: project, members: members, channel: channel, old_wam: old} do
      attributes = %{
        "name" => "before",
        "destination_url" => channel.destination_url,
        "client_auth_method_ids" => [old.id]
      }

      events = audit_events(channel.id)

      body =
        members.editor
        |> put_channel(project, channel.id, attributes)
        |> json_response(200)

      assert body["data"]["attributes"]["lock_version"] == 0
      assert audit_events(channel.id) == events
    end

    test "a viewer may not edit it", %{
      project: project,
      members: members,
      channel: channel
    } do
      members.viewer
      |> put_channel(project, channel.id, %{
        "name" => "x",
        "destination_url" => "https://x.example.org"
      })
      |> assert_problem(403, :forbidden, [])

      assert Channels.get_channel(channel.id).name == "before"
    end
  end

  describe "stale writes" do
    test "a lock_version someone else moved on is 409 concurrent_edit",
         %{project: project, members: members} do
      channel = insert(:channel, project: project, name: "n", lock_version: 3)

      members.editor
      |> put_channel(project, channel.id, %{
        "name" => "changed",
        "destination_url" => channel.destination_url,
        "lock_version" => 2
      })
      |> assert_problem(409, :concurrent_edit, [])

      assert Channels.get_channel(channel.id).name == "n"
    end
  end
end
