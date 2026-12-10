defmodule LightningWeb.API.Sandboxes.CreatingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Collections
  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    user = insert(:user)
    token = Lightning.Accounts.generate_api_token(user)

    %{
      user: user,
      conn: put_req_header(conn, "authorization", "Bearer " <> token)
    }
  end

  defp parent_with(user, role, attrs \\ []) do
    insert(
      :project,
      Keyword.merge(
        [project_users: [%{user: user, role: role}]],
        attrs
      )
    )
  end

  describe "creating" do
    test "an editor creates a sandbox under the id they chose, copying the parent",
         %{conn: conn, user: user} do
      owner = insert(:user)
      viewer = insert(:user)

      parent =
        insert(:project,
          retention_policy: :retain_with_errors,
          concurrency: 3,
          project_users: [
            %{user: user, role: :editor},
            %{user: owner, role: :owner},
            %{user: viewer, role: :viewer}
          ]
        )

      workflow = insert(:simple_workflow, project: parent, name: "intake")
      credential = insert(:credential, user: owner)

      project_credential =
        insert(:project_credential, project: parent, credential: credential)

      channel =
        insert(:channel,
          project: parent,
          name: "dhis2-proxy",
          destination_url: "https://dhis2.example.org"
        )

      insert(:channel_auth_method,
        channel: channel,
        role: :destination,
        webhook_auth_method: nil,
        project_credential: project_credential
      )

      named =
        insert(:dataclip,
          project: parent,
          name: "sample",
          type: :saved_input,
          body: %{"a" => 1}
        )

      collection = insert(:collection, project: parent, name: "patients")
      insert(:collection_item, collection: collection, key: "k", value: "v")

      id = Ecto.UUID.generate()

      conn =
        put(conn, ~p"/api/projects/#{parent}/sandboxes/#{id}", %{
          "name" => "staging",
          "color" => "#336699",
          "env" => "staging",
          "dataclip_ids" => [named.id]
        })

      assert %{"data" => data} = json_response(conn, 201)
      assert data["id"] == id
      assert data["attributes"]["name"] == "staging"
      assert data["attributes"]["env"] == "staging"
      assert get_resp_header(conn, "location") == ["/api/projects/#{id}"]

      assert Enum.sort_by(data["attributes"]["members"], & &1["email"]) ==
               Enum.sort_by(
                 [
                   %{"email" => user.email, "role" => "owner"},
                   %{"email" => owner.email, "role" => "admin"},
                   %{"email" => viewer.email, "role" => "viewer"}
                 ],
                 & &1["email"]
               )

      sandbox =
        Projects.get_project!(id)
        |> Repo.preload([
          :project_credentials,
          workflows: :triggers
        ])

      assert sandbox.parent_id == parent.id
      assert sandbox.color == "#336699"
      assert sandbox.retention_policy == :retain_with_errors
      assert sandbox.concurrency == 3

      assert [%{name: "intake", triggers: triggers}] = sandbox.workflows
      refute workflow.id == hd(sandbox.workflows).id
      assert Enum.all?(triggers, &(&1.enabled == false))

      assert [%{credential_id: credential_id} = sandbox_link] =
               sandbox.project_credentials

      assert credential_id == credential.id

      assert [sandbox_channel] =
               Repo.all(
                 from c in Lightning.Channels.Channel,
                   where: c.project_id == ^id,
                   preload: :channel_auth_methods
               )

      assert %{
               name: "dhis2-proxy",
               destination_url: "https://dhis2.example.org",
               enabled: false,
               channel_auth_methods: [destination]
             } = sandbox_channel

      assert destination.role == :destination
      assert destination.project_credential_id == sandbox_link.id

      assert [%{name: "sample", type: :saved_input}] =
               Repo.all(
                 from d in Lightning.Invocation.Dataclip,
                   where: d.project_id == ^id
               )

      assert [%{name: "patients"} = copied] =
               Collections.list_project_collections(sandbox)

      assert Repo.aggregate(
               from(i in Lightning.Collections.Item,
                 where: i.collection_id == ^copied.id
               ),
               :count
             ) == 0
    end

    test "sending the same request again answers 200 with the sandbox unchanged",
         %{conn: conn, user: user} do
      parent = parent_with(user, :editor)
      id = Ecto.UUID.generate()
      path = ~p"/api/projects/#{parent}/sandboxes/#{id}"

      assert %{"data" => %{"id" => ^id}} =
               conn |> put(path, %{"name" => "staging"}) |> json_response(201)

      assert %{"data" => %{"id" => ^id, "attributes" => %{"name" => "staging"}}} =
               conn |> put(path, %{"name" => "other"}) |> json_response(200)

      assert [_one] = Projects.list_sandboxes(parent.id)
    end

    test "refuses the parent's maximum nesting depth", %{conn: conn, user: user} do
      Mox.stub(Lightning.MockConfig, :max_sandbox_nesting_depth, fn -> 1 end)

      root = parent_with(user, :owner)

      sandbox =
        insert(:project,
          parent: root,
          project_users: [%{user: user, role: :owner}]
        )

      conn =
        put(
          conn,
          ~p"/api/projects/#{sandbox}/sandboxes/#{Ecto.UUID.generate()}",
          %{
            "name" => "deeper"
          }
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "path" => "project_id",
          "code" => "not_allowed",
          "detail" => "is at the instance's maximum sandbox nesting depth"
        }
      ])
    end

    test "refuses a name a sibling already has, a bad env and a dataclip it can't copy",
         %{conn: conn, user: user} do
      parent = parent_with(user, :editor)
      insert(:project, parent: parent, name: "staging")
      unnamed = insert(:dataclip, project: parent, name: nil)

      conn =
        put(
          conn,
          ~p"/api/projects/#{parent}/sandboxes/#{Ecto.UUID.generate()}",
          %{
            "name" => "staging",
            "env" => "Not An Env!",
            "dataclip_ids" => [unnamed.id],
            "owner" => "me"
          }
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/owner",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/dataclip_ids",
          "code" => "not_found",
          "detail" => "names a dataclip that can't be copied"
        },
        %{
          "pointer" => "#/env",
          "code" => "format",
          "detail" => "must be a short slug"
        }
      ])

      conn =
        put(
          recycle(conn),
          ~p"/api/projects/#{parent}/sandboxes/#{Ecto.UUID.generate()}",
          %{"name" => "staging"}
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])
    end

    test "an id held by another project is 409 id_taken", %{
      conn: conn,
      user: user
    } do
      parent = parent_with(user, :editor)
      elsewhere = insert(:project)

      conn =
        put(conn, ~p"/api/projects/#{parent}/sandboxes/#{elsewhere.id}", %{
          "name" => "x"
        })

      assert_problem(conn, 409, :id_taken, [])
    end
  end

  describe "who may create" do
    test "a viewer, a non-member and an unmet MFA requirement get the same 403 for any id",
         %{conn: conn, user: user} do
      viewer_parent = parent_with(user, :viewer)
      stranger_parent = insert(:project)
      mfa_parent = parent_with(user, :editor, requires_mfa: true)
      existing = insert(:project, parent: viewer_parent)

      for parent <- [viewer_parent, stranger_parent, mfa_parent],
          id <- [existing.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> put("/api/projects/#{parent.id}/sandboxes/#{id}", %{"name" => "x"})
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "an editor hears 400 for an id that isn't a UUID", %{
      conn: conn,
      user: user
    } do
      parent = parent_with(user, :editor)

      conn
      |> put("/api/projects/#{parent.id}/sandboxes/nope", %{"name" => "x"})
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "a parent scheduled for deletion is 409", %{conn: conn, user: user} do
      parent =
        parent_with(user, :editor, scheduled_deletion: DateTime.utc_now())

      conn
      |> put(
        "/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
        %{"name" => "x"}
      )
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "the service account is refused, since a sandbox needs a person as owner",
         %{user: user} do
      parent = parent_with(user, :owner)

      {conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(
          build_conn(),
          ["projects:write"]
        )

      conn
      |> put(
        "/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
        %{"name" => "x"}
      )
      |> assert_problem(403, :forbidden, [])
    end

    test "a token without projects:write is refused", %{user: user} do
      parent = parent_with(user, :owner)

      {conn, _account} =
        Lightning.ServiceAccountHelpers.with_service_account(
          build_conn(),
          ["credentials:write"]
        )

      conn
      |> put(
        "/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
        %{"name" => "x"}
      )
      |> assert_problem(403, :insufficient_scope, [])
    end
  end

  describe "listing" do
    test "lists only live sandboxes the caller collaborates on", %{
      conn: conn,
      user: user
    } do
      parent = parent_with(user, :viewer)

      mine =
        insert(:project,
          parent: parent,
          name: "a-mine",
          project_users: [%{user: user, role: :viewer}]
        )

      insert(:project, parent: parent, name: "b-not-mine")

      insert(:project,
        parent: parent,
        name: "c-scheduled",
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user: user, role: :admin}]
      )

      grandchild_parent = mine

      insert(:project,
        parent: grandchild_parent,
        name: "d-deeper",
        project_users: [%{user: user, role: :admin}]
      )

      body =
        conn |> get(~p"/api/projects/#{parent}/sandboxes") |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [mine.id]
      assert body["meta"]["total_entries"] == 1
    end

    test "a non-member, or a member who hasn't met MFA, is refused", %{
      conn: conn,
      user: user
    } do
      for parent <- [
            insert(:project),
            parent_with(user, :viewer, requires_mfa: true)
          ] do
        conn
        |> get(~p"/api/projects/#{parent}/sandboxes")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
